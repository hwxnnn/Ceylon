import CryptoKit
import Foundation

/// Local adapters write lifecycle metadata only, never prompts or tool arguments.
struct AgentSignal: Codable {
    var version = 1
    var family: String
    var session: String
    var pid: Int32
    var startedAt: TimeInterval
    var updatedAt: TimeInterval
    var working: Bool
}

struct AgentSignalStore {
    let directory: URL

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ceylon/AgentActivity")) {
        self.directory = directory
    }

    func write(_ signal: AgentSignal) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let digest = SHA256.hash(data: Data(signal.session.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("\(signal.family)-\(signal.pid)-\(digest).json")
        if !signal.working {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { }
            return
        }
        try JSONEncoder().encode(signal).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func endCursorSession(_ session: String, pid: Int32) {
        for file in files() {
            guard let signal = read(file), signal.family == "cursor", signal.pid == pid,
                  signal.session.hasPrefix(session + "/") else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    func activeAgents(processes: [RunningProcessInfo], applications: [RunningApplicationInfo],
                      now: Date = Date(), startTime: (Int32) -> TimeInterval? = ProcessSnapshot.startTime) -> Set<CodingAgent> {
        let owners = Dictionary(processes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var active = Set<CodingAgent>()
        for file in files() {
            guard let signal = read(file), signal.version == 1,
                  signal.startedAt.isFinite, signal.updatedAt.isFinite else { continue }
            let age = now.timeIntervalSince1970 - signal.updatedAt
            // Only publishers remove records. An atomic renewal can replace the file after this read.
            // Hook-based adapters can't renew a lease while a tool runs or an approval is pending.
            guard signal.working, age < (["cursor", "antigravity"].contains(signal.family) ? 300 : 35),
                  let process = owners[signal.pid], let started = startTime(signal.pid),
                  abs(started - signal.startedAt) < 2,
                  age >= -5,
                  let agent = Self.agent(family: signal.family, process: process, owners: owners,
                                         applications: applications) else { continue }
            active.insert(agent)
        }
        return active
    }

    static func agent(family: String, process: RunningProcessInfo, owners: [Int32: RunningProcessInfo],
                      applications: [RunningApplicationInfo]) -> CodingAgent? {
        let cli: CodingAgent
        let desktop: CodingAgent?
        switch family {
        case "cursor": cli = .cursorCLI; desktop = .cursorDesktop
        case "opencode": cli = .opencodeCLI; desktop = .opencodeDesktop
        case "pi": cli = .piCLI; desktop = nil
        case "antigravity": cli = .antigravityCLI; desktop = .antigravityDesktop
        default: return nil
        }
        guard process.codingAgent == cli || (desktop != nil && process.codingAgent == desktop) else { return nil }
        var current = process.id
        var seen = Set<Int32>()
        while current > 1, seen.insert(current).inserted {
            if let desktop,
               applications.contains(where: { $0.processID == current && desktop.bundleIdentifiers.contains($0.bundleIdentifier) }) ||
                owners[current]?.codingAgent == desktop { return desktop }
            guard let parent = owners[current]?.parentID else { break }
            current = parent
        }
        return process.codingAgent == desktop ? desktop : cli
    }

    private func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }

    private func read(_ file: URL) -> AgentSignal? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16_384,
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(AgentSignal.self, from: data)
    }
}

enum CursorActivityEvent {
    static let events = ["beforeSubmitPrompt", "afterAgentThought", "afterShellExecution", "afterMCPExecution",
                         "postToolUse", "postToolUseFailure", "afterAgentResponse", "stop", "sessionEnd"]

    static func working(_ event: String, payload: [String: Any]) -> Bool? {
        switch event {
        case "beforeSubmitPrompt", "afterAgentThought", "afterShellExecution", "afterMCPExecution", "postToolUse": return true
        case "postToolUseFailure": return payload["is_interrupt"] as? Bool != true && payload["failure_type"] as? String != "permission_denied"
        case "afterAgentResponse", "stop", "sessionEnd": return false
        default: return nil
        }
    }
}

enum CursorHookConfiguration {
    static let suffix = " --ceylon-cursor-hook"

    static func merging(_ data: Data?, command: String) throws -> Data {
        var config: [String: Any] = [:]
        if let data, !data.isEmpty {
            guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw invalid() }
            config = value
        }
        if let value = config["hooks"], !(value is [String: Any]) { throw invalid() }
        var hooks = config["hooks"] as? [String: Any] ?? [:]
        let original = config, originalHooks = hooks
        let entry: [String: Any] = ["command": command, "timeout": 5, "failClosed": false]
        for event in CursorActivityEvent.events {
            if let value = hooks[event], !(value is [[String: Any]]) { throw invalid() }
            var entries = hooks[event] as? [[String: Any]] ?? []
            entries.removeAll(where: isCeylonHook)
            entries.append(entry)
            hooks[event] = entries
        }
        config["hooks"] = hooks
        if config["version"] == nil { config["version"] = 1 }
        return try JSONText.edit(data, expecting: config) { text in
            if original["version"] == nil { try text.append(1, key: "version", to: []) }
            if original["hooks"] == nil { try text.append([String: Any](), key: "hooks", to: []) }
            for event in CursorActivityEvent.events {
                guard let entries = originalHooks[event] as? [[String: Any]] else {
                    try text.append([entry], key: event, to: [.key("hooks")])
                    continue
                }
                for index in entries.indices.reversed() where isCeylonHook(entries[index]) {
                    try text.remove([.key("hooks"), .key(event), .index(index)])
                }
                try text.append(entry, to: [.key("hooks"), .key(event)])
            }
        }
    }

    static func containsCeylonHook(_ data: Data) -> Bool {
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = config["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ($0 as? [[String: Any]])?.contains(where: isCeylonHook) == true }
    }

    /// Removes Ceylon's entries and any event list that only contained them.
    static func removing(_ data: Data) throws -> Data {
        guard var config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = config["hooks"] as? [String: Any] else { throw invalid() }
        let original = hooks
        for (event, value) in hooks {
            guard var entries = value as? [[String: Any]], entries.contains(where: isCeylonHook) else { continue }
            entries.removeAll(where: isCeylonHook)
            if entries.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = entries }
        }
        config["hooks"] = hooks
        return try JSONText.edit(data, expecting: config) { text in
            for (event, value) in original {
                guard let entries = value as? [[String: Any]], entries.contains(where: isCeylonHook) else { continue }
                if entries.allSatisfy(isCeylonHook) { try text.remove([.key("hooks"), .key(event)]); continue }
                for index in entries.indices.reversed() where isCeylonHook(entries[index]) {
                    try text.remove([.key("hooks"), .key(event), .index(index)])
                }
            }
        }
    }

    private static func isCeylonHook(_ entry: [String: Any]) -> Bool {
        (entry["command"] as? String)?.hasSuffix(suffix) == true
    }

    private static func invalid() -> Error {
        NSError(domain: "Ceylon.AgentIntegration", code: 1, userInfo: [
            NSLocalizedDescriptionKey: String(localized: "Cursor’s hooks file has an unsupported format. Existing hooks were left unchanged.")
        ])
    }
}

enum AntigravityActivityEvent {
    static let toolEvents = ["PostToolUse"]
    static let flatEvents = ["PreInvocation", "PostInvocation", "Stop"]

    /// PreToolUse is not observed: it fires before approval prompts and expects a permission decision.
    static func working(_ event: String, payload: [String: Any]) -> Bool? {
        switch event {
        case "PreInvocation", "PostInvocation", "PostToolUse": return true
        // Longer commands move to the background, which ends the turn until they finish and Antigravity continues.
        case "Stop": return payload["fullyIdle"] as? Bool == false && payload["terminationReason"] as? String != "USER_CANCELED"
        default: return nil
        }
    }
}

/// Antigravity's shared `~/.gemini/config/hooks.json` maps hook names to event handlers.
/// Ceylon owns one named hook and never edits the others.
enum AntigravityHookConfiguration {
    static let suffix = " --ceylon-antigravity-hook"
    static let name = "ceylon-activity"

    static func merging(_ data: Data?, command: String) throws -> Data {
        var config: [String: Any] = [:]
        if let data, !data.isEmpty {
            guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw invalid() }
            config = value
        }
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        var hook: [String: Any] = [:]
        for event in AntigravityActivityEvent.flatEvents { hook[event] = [handler] }
        for event in AntigravityActivityEvent.toolEvents { hook[event] = [["matcher": "*", "hooks": [handler]]] }
        let replaces = config[name] != nil
        config[name] = hook
        return try JSONText.edit(data, expecting: config) { text in
            if replaces { try text.remove([.key(name)]) }
            try text.append(hook, key: name, to: [])
        }
    }

    static func containsCeylonHook(_ data: Data) -> Bool {
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hook = config[name] as? [String: Any],
              let handlers = hook["Stop"] as? [[String: Any]] else { return false }
        return handlers.contains { ($0["command"] as? String)?.hasSuffix(suffix) == true }
    }

    /// Removes Ceylon's named hook. Returns nil when nothing else remains in the file.
    static func removing(_ data: Data) throws -> Data? {
        guard var config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw invalid() }
        config.removeValue(forKey: name)
        if config.isEmpty { return nil }
        return try JSONText.edit(data, expecting: config) { try $0.remove([.key(name)]) }
    }

    private static func invalid() -> Error {
        NSError(domain: "Ceylon.AgentIntegration", code: 3, userInfo: [
            NSLocalizedDescriptionKey: String(localized: "Antigravity’s hooks file has an unsupported format. Existing hooks were left unchanged.")
        ])
    }
}
