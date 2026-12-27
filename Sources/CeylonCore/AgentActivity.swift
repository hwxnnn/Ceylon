import Foundation
import Darwin

/// Only lifecycle fields are inspected. Message text is not retained or reported.
enum AgentActivityRecord {
    static func working(_ data: Data, codex: Bool) -> Bool? {
        guard let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = record["type"] as? String else { return nil }
        if codex {
            let payload = record["payload"] as? [String: Any] ?? [:]
            if type == "event_msg", let event = payload["type"] as? String {
                switch event {
                case "task_started": return true
                case "task_complete", "turn_aborted", "session_end", "exec_approval_request", "apply_patch_approval_request": return false
                default: return nil
                }
            }
            if type == "response_item", payload["type"] as? String == "function_call" {
                let name = payload["name"] as? String ?? ""
                if ["request_user_input", "functions.request_user_input"].contains(name) { return false }
            }
            if type == "response_item", payload["type"] as? String == "function_call_output" { return true }
            return nil
        }
        let message = record["message"] as? [String: Any] ?? [:]
        let content = message["content"] as? [[String: Any]] ?? []
        if type == "assistant" {
            if content.contains(where: { ["AskUserQuestion", "ExitPlanMode"].contains($0["name"] as? String ?? "") }) { return false }
            switch message["stop_reason"] as? String {
            case "end_turn", "stop_sequence", "max_tokens", "refusal": return false
            case "tool_use": return true
            default: return nil
            }
        }
        if type == "user" {
            // A summary doesn't start a turn. /compact writes one while idle, and an automatic one leaves the turn as it was.
            if record["isMeta"] as? Bool == true || record["isCompactSummary"] as? Bool == true { return nil }
            let text = message["content"] as? String ?? content.lazy.compactMap { $0["text"] as? String }.first ?? ""
            // Cancelling a turn is recorded as a user message.
            if text.hasPrefix("[Request interrupted by user") { return false }
            // Local commands such as /model don't start a turn. Prompt commands begin with <command-message> instead.
            if text.hasPrefix("<command-name>") || text.hasPrefix("<local-command-") { return nil }
            return true
        }
        if type == "api-request" { return true }
        // An api_error is retried within the turn. Giving up is recorded as a finished assistant message.
        if type == "system", ["turn_duration", "stop_hook_summary", "permission_request"].contains(record["subtype"] as? String ?? "") { return false }
        return nil
    }
}

final class AgentActivityDetector: @unchecked Sendable {
    /// What a turn was doing when its log went quiet.
    private enum QuietWork {
        /// Nothing that could be waiting for the user.
        case unattended
        /// A command or tool that hasn't finished, or an approval that hasn't been answered.
        case pending(since: Date)
        /// Nothing to wait for, as in a log left behind by an earlier session.
        case none
    }

    private struct Entry { let size: UInt64; let modified: Date; let inode: UInt64; let working: Bool; var quiet: QuietWork? }
    /// Neither agent logs an approval prompt, so a log quiet for this long needs other evidence of work.
    static let quietLimit: TimeInterval = 300
    private var cache: [String: Entry] = [:]
    /// Hermes can be too busy to answer in time, so its last answer stands for a few seconds.
    private var hermesAnswer: (working: Bool, date: Date)?
    private let cacheLock = NSLock()
    private let claudeProjects: URL
    /// Claude Code keeps a status file here for each running process.
    private let claudeSessions: URL
    private let hermes: HermesGateway

    init(claudeProjects: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects"),
         hermes: HermesGateway = HermesGateway()) {
        self.claudeProjects = claudeProjects
        claudeSessions = claudeProjects.deletingLastPathComponent().appendingPathComponent("sessions")
        self.hermes = hermes
    }

    /// Session logs are read only for the requested products.
    func activeAgents(processes: [RunningProcessInfo], applications: [RunningApplicationInfo],
                      products: Set<AgentProduct> = Set(AgentProduct.allCases)) -> Set<CodingAgent> {
        var active = AgentSignalStore().activeAgents(processes: processes, applications: applications)
            .filter { products.contains($0.product) }
        if products.contains(.hermes), isHermesWorking() { active.insert(.hermes) }
        let parents = Dictionary(processes.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        let desktopPIDs = Set(applications.filter {
            CodingAgent.codexDesktop.bundleIdentifiers.union(CodingAgent.claudeDesktop.bundleIdentifiers).contains($0.bundleIdentifier)
        }.map(\.processID))
        var visitedFiles = Set<String>()
        let claudeFolders = Dictionary(uniqueKeysWithValues: Set(processes.filter { products.contains(.claudeCode) && $0.codingAgent == .claudeCLI }.map(\.id))
            .compactMap { id in ProcessSnapshot.workingDirectory(for: id).map { (id, Self.claudeProjectName(for: $0)) } })
        for process in processes {
            let isCodex = process.executableName == "codex" || process.executableName == "codex-cli" || process.codingAgent == .codexCLI
            let isClaude = process.codingAgent == .claudeCLI
            guard (isCodex && products.contains(.codex)) || (isClaude && products.contains(.claudeCode)) else { continue }
            var desktop = process.executablePath.contains(".app/Contents/")
            var parent = process.id
            var seen = Set<Int32>()
            while parent > 1 && seen.insert(parent).inserted {
                if desktopPIDs.contains(parent) { desktop = true; break }
                guard let next = parents[parent] else { break }
                parent = next
            }
            let agent: CodingAgent = isCodex ? (desktop ? .codexDesktop : .codexCLI) : (desktop ? .claudeDesktop : .claudeCLI)
            if isClaude, let working = isClaudeWorking(pid: process.id) {
                if working { active.insert(agent) }
                continue
            }
            var files = openSessionFiles(pid: process.id, codex: isCodex)
            if isClaude && files.isEmpty { files = recentClaudeFiles(process: process, folders: claudeFolders) }
            for file in files {
                visitedFiles.insert(file.path)
                if isWorking(file, codex: isCodex), isFresh(file) || isBusyWhileQuiet(file, codex: isCodex, pid: process.id, parents: parents, processes: processes) {
                    active.insert(agent)
                }
            }
        }
        cacheLock.withLock { cache = cache.filter { visitedFiles.contains($0.key) } }
        return active
    }

    private func isHermesWorking() -> Bool {
        let answer = hermes.isWorking()
        return cacheLock.withLock {
            if let answer { hermesAnswer = (answer, Date()) }
            return hermesAnswer.map { $0.working && (0..<10).contains(Date().timeIntervalSince($0.date)) } ?? false
        }
    }

    func isWorking(_ url: URL, codex: Bool) -> Bool {
        // URL resource values can be cached across writes; stat afresh each poll.
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = values[.size] as? NSNumber, let modified = values[.modificationDate] as? Date,
              let inode = values[.systemFileNumber] as? NSNumber else { return false }
        if let entry = cacheLock.withLock({ cache[url.path] }), entry.size == size.uint64Value,
           entry.modified == modified, entry.inode == inode.uint64Value { return entry.working }
        var working = false
        try? scanBackwards(url) { line in
            guard let state = AgentActivityRecord.working(line, codex: codex) else { return false }
            working = state
            return true
        }
        cacheLock.withLock { cache[url.path] = Entry(size: size.uint64Value, modified: modified, inode: inode.uint64Value, working: working) }
        return working
    }

    /// What Claude Code says it's doing, including waiting for an approval, which its log leaves out.
    /// Returns nil for versions without a status file, or a status this version of Ceylon doesn't know.
    private func isClaudeWorking(pid: Int32) -> Bool? {
        guard let data = try? Data(contentsOf: claudeSessions.appendingPathComponent("\(pid).json")), data.count <= 65_536,
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              // A crash leaves the file behind, and its process ID can be used again.
              let written = record["startedAt"] as? Double, let started = ProcessSnapshot.startTime(for: pid),
              written / 1_000 >= started - 2 else { return nil }
        switch record["status"] as? String {
        case "busy": return true
        // "shell" means the turn is over but a background command, such as a development server, is still running.
        case "waiting", "idle", "shell": return false
        default: return nil
        }
    }

    private func isFresh(_ url: URL) -> Bool {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return modified.map { Date().timeIntervalSince($0) < Self.quietLimit } ?? false
    }

    /// Tells a long command or subagent, which logs nothing until it finishes, from an unanswered approval or an abandoned log.
    private func isBusyWhileQuiet(_ url: URL, codex: Bool, pid: Int32, parents: [Int32: Int32], processes: [RunningProcessInfo]) -> Bool {
        let work = cacheLock.withLock({ cache[url.path]?.quiet }) ?? (codex ? codexQuietWork(url) : claudeQuietWork(url))
        cacheLock.withLock { cache[url.path]?.quiet = work }
        switch work {
        case .unattended: return true
        case .none: return false
        case .pending(let start):
            return (!codex && hasWorkingSubagent(url)) || hasCommand(of: pid, since: start, parents: parents, processes: processes)
        }
    }

    /// An approval prompt has no process yet. Brief ones, such as a status line script, don't count.
    private func hasCommand(of pid: Int32, since start: Date, parents: [Int32: Int32], processes: [RunningProcessInfo]) -> Bool {
        processes.contains { process in
            // Claude Code runs caffeinate itself, including while it waits. Codex keeps its code mode host open after a call.
            guard process.id != pid, !["caffeinate", "codex-code-mode-host"].contains(process.executableName) else { return false }
            var current = process.parentID
            var seen = Set<Int32>()
            while current > 1, current != pid, seen.insert(current).inserted { current = parents[current] ?? 0 }
            guard current == pid, let started = ProcessSnapshot.startTime(for: process.id) else { return false }
            return started >= start.timeIntervalSince1970 - 1 && Date().timeIntervalSince1970 - started >= 5
        }
    }

    /// Subagents have their own logs, in a folder named after the session.
    private func hasWorkingSubagent(_ session: URL) -> Bool {
        let folder = session.deletingPathExtension().appendingPathComponent("subagents")
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            if file.pathExtension == "jsonl", isFresh(file), isWorking(file, codex: false) { return true }
        }
        return false
    }

    /// Looks for a tool in the last message that has no result yet.
    private func claudeQuietWork(_ url: URL) -> QuietWork {
        var finished = Set<String>()
        var message: String??
        var start: Date?
        try? scanBackwards(url) { line in
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any], record["isSidechain"] as? Bool != true,
                  let type = record["type"] as? String, type == "user" || type == "assistant" else { return false }
            let body = record["message"] as? [String: Any] ?? [:]
            let content = body["content"] as? [[String: Any]] ?? []
            if type == "user" {
                let results = content.compactMap { $0["tool_use_id"] as? String }
                finished.formUnion(results)
                return false
            }
            // Tools that run together are separate records of one message.
            let id = body["id"] as? String
            if let message, message != id { return true }
            message = .some(id)
            for tool in content where tool["type"] as? String == "tool_use" && !finished.contains(tool["id"] as? String ?? "") {
                let date = Self.timestamp(record) ?? self.modified(url)
                start = min(start ?? date, date)
            }
            return false
        }
        return start.map { .pending(since: $0) } ?? .none
    }

    /// Codex only asks when its approval policy allows it, and always about a call that has no output yet.
    private func codexQuietWork(_ url: URL) -> QuietWork {
        var finished = Set<String>()
        var policy: String?
        var hasPendingCall = false
        var firstCall: Date?
        var foundTurn = false
        try? scanBackwards(url) { line in
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
            let payload = record["payload"] as? [String: Any] ?? [:]
            if record["type"] as? String == "turn_context", policy == nil { policy = payload["approval_policy"] as? String ?? "custom" }
            if !foundTurn {
                let type = payload["type"] as? String ?? ""
                let call = payload["call_id"] as? String ?? ""
                if type.hasSuffix("_call_output") { finished.insert(call) }
                else if type.hasSuffix("_call"), payload["call_id"] != nil {
                    if !finished.contains(call) { hasPendingCall = true }
                    firstCall = Self.timestamp(record) ?? self.modified(url)
                } else if type == "task_started" { foundTurn = true }
            }
            return foundTurn && policy != nil
        }
        // A command can outlast the call that started it, so any since the turn's first call counts.
        // Codex starts its MCP servers before that, at the beginning of the turn.
        return policy == "never" || !hasPendingCall ? .unattended : .pending(since: firstCall ?? modified(url))
    }

    private func modified(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? Date()
    }

    private static func timestamp(_ record: [String: Any]) -> Date? {
        guard let text = record["timestamp"] as? String else { return nil }
        return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }

    /// Reads complete lines from the end until `visit` returns true.
    private func scanBackwards(_ url: URL, visit: (Data) -> Bool) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var end = try handle.seekToEnd()
        var suffix = Data()
        var skipLast = false
        var firstChunk = true
        // Search backwards with bounded memory; long-running turns may start far back.
        while end > 0 {
            let start = end > 262_144 ? end - 262_144 : 0
            try handle.seek(toOffset: start)
            var block = try handle.read(upToCount: Int(end - start)) ?? Data()
            if firstChunk { skipLast = block.last != 10; firstChunk = false }
            block.append(suffix)
            let lines = block.split(separator: 10, omittingEmptySubsequences: false)
            let lower = start == 0 ? 0 : 1
            if lines.count > lower {
                for index in stride(from: lines.count - 1, through: lower, by: -1) {
                    if skipLast && index == lines.count - 1 { continue }
                    if visit(Data(lines[index])) { return }
                }
            }
            let leading = lines.first.map { Data($0) } ?? Data()
            suffix = leading.count <= 2_097_152 ? leading : Data()
            skipLast = leading.count > 2_097_152
            end = start
        }
    }

    private func openSessionFiles(pid: Int32, codex: Bool) -> [URL] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 32)
        let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        var files = Set<String>()
        for fd in fds.prefix(Int(max(0, used)) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout.size(ofValue: info))) > 0 else { continue }
            let path = withUnsafePointer(to: &info.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if path.hasSuffix(".jsonl") && (codex ? path.contains("/sessions/") : (path.contains("/projects/") || path.contains("claude-code-sessions/"))) {
                files.insert(path)
            }
        }
        return files.map { URL(fileURLWithPath: $0) }
    }

    /// Claude Code names a project's log folder after its NFC-normalized path, replacing every UTF-16 unit except ASCII letters and digits.
    static func claudeProjectName(for path: String) -> String {
        path.precomposedStringWithCanonicalMapping.utf16.map { unit in
            guard let scalar = Unicode.Scalar(unit), scalar.isASCII, scalar.properties.isAlphabetic || (48...57).contains(unit) else { return "-" }
            return String(scalar)
        }.joined()
    }

    private func recentClaudeFiles(process: RunningProcessInfo, folders: [Int32: String]) -> [URL] {
        guard let key = folders[process.id] else { return [] }
        let root = claudeProjects.appendingPathComponent(key)
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sessionID = process.arguments.firstIndex(of: "--session-id").flatMap { index in
            process.arguments.indices.contains(index + 1) ? process.arguments[index + 1] : nil
        }
        // Logs don't name their process, so consider as many recent sessions as there are processes in this folder.
        let sessions = sessionID == nil ? folders.values.filter { $0 == key }.count : 1
        // One quiet for a while must also show a running command or subagent, so an abandoned log can't hold sleep forever.
        return files.filter { url in
            url.pathExtension == "jsonl" && (sessionID == nil || url.deletingPathExtension().lastPathComponent == sessionID)
        }.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
            ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }.prefix(sessions).map { $0 }
    }
}
