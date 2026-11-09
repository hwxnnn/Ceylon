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
        if type == "user" { return record["isMeta"] as? Bool == true ? nil : true }
        if type == "api-request" { return true }
        if type == "system", ["turn_duration", "stop_hook_summary", "api_error", "permission_request"].contains(record["subtype"] as? String ?? "") { return false }
        return nil
    }
}

final class AgentActivityDetector: @unchecked Sendable {
    private struct Entry { let size: UInt64; let modified: Date; let inode: UInt64; let working: Bool }
    private var cache: [String: Entry] = [:]
    private let cacheLock = NSLock()

    func activeAgents(processes: [RunningProcessInfo], applications: [RunningApplicationInfo]) -> Set<CodingAgent> {
        var active = AgentSignalStore().activeAgents(processes: processes, applications: applications)
        let parents = Dictionary(processes.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        let desktopPIDs = Set(applications.filter {
            CodingAgent.codexDesktop.bundleIdentifiers.union(CodingAgent.claudeDesktop.bundleIdentifiers).contains($0.bundleIdentifier)
        }.map(\.processID))
        var visitedFiles = Set<String>()
        for process in processes {
            let isCodex = process.executableName == "codex" || process.executableName == "codex-cli" || process.codingAgent == .codexCLI
            let isClaude = process.codingAgent == .claudeCLI
            guard isCodex || isClaude else { continue }
            var desktop = process.executablePath.contains(".app/Contents/")
            var parent = process.id
            var seen = Set<Int32>()
            while parent > 1 && seen.insert(parent).inserted {
                if desktopPIDs.contains(parent) { desktop = true; break }
                guard let next = parents[parent] else { break }
                parent = next
            }
            let agent: CodingAgent = isCodex ? (desktop ? .codexDesktop : .codexCLI) : (desktop ? .claudeDesktop : .claudeCLI)
            var files = openSessionFiles(pid: process.id, codex: isCodex)
            if isClaude && files.isEmpty { files = recentClaudeFiles(process: process) }
            for file in files {
                visitedFiles.insert(file.path)
                if isWorking(file, codex: isCodex) { active.insert(agent) }
            }
        }
        cacheLock.withLock { cache = cache.filter { visitedFiles.contains($0.key) } }
        return active
    }

    func isWorking(_ url: URL, codex: Bool) -> Bool {
        // URL resource values can be cached across writes; stat afresh each poll.
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = values[.size] as? NSNumber, let modified = values[.modificationDate] as? Date,
              let inode = values[.systemFileNumber] as? NSNumber else { return false }
        if let entry = cacheLock.withLock({ cache[url.path] }), entry.size == size.uint64Value,
           entry.modified == modified, entry.inode == inode.uint64Value { return entry.working }
        let working = (try? latestState(url, codex: codex)) ?? false
        cacheLock.withLock { cache[url.path] = Entry(size: size.uint64Value, modified: modified, inode: inode.uint64Value, working: working) }
        return working
    }

    private func latestState(_ url: URL, codex: Bool) throws -> Bool {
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
                    if let state = AgentActivityRecord.working(Data(lines[index]), codex: codex) { return state }
                }
            }
            let leading = lines.first.map(Data.init) ?? Data()
            suffix = leading.count <= 2_097_152 ? leading : Data()
            skipLast = leading.count > 2_097_152
            end = start
        }
        return false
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

    private func recentClaudeFiles(process: RunningProcessInfo) -> [URL] {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(process.id, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0 else { return [] }
        let cwd = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        let key = cwd.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects/\(key)")
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sessionID = process.arguments.firstIndex(of: "--session-id").flatMap { index in
            process.arguments.indices.contains(index + 1) ? process.arguments[index + 1] : nil
        }
        // A live process plus a fresh matching session prevents abandoned logs holding sleep forever.
        return files.filter { url in
            guard url.pathExtension == "jsonl", sessionID == nil || url.deletingPathExtension().lastPathComponent == sessionID,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return Date().timeIntervalSince(date) < 300
        }.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
            ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }.prefix(1).map { $0 }
    }
}
