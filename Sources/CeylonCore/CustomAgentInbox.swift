import Foundation

/// Custom agents added from the command line, waiting for the app to save them.
/// Only the app writes its preferences, so a change made while it's running isn't lost.
struct CustomAgentInbox {
    struct Request: Codable, Equatable {
        var name: String
        var script: String
    }

    static let maximumScriptSize = 256 * 1_024

    var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Ceylon/CustomAgentRequests", isDirectory: true)

    /// Returns the request's file, which the app deletes once the agent is saved.
    func add(_ request: Request) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Names sort by time, so the last of several requests for one agent wins.
        let time = String(format: "%020.6f", Date().timeIntervalSince1970)
        let file = directory.appendingPathComponent("\(time)-\(UUID().uuidString).json")
        try JSONEncoder().encode(request).write(to: file, options: .atomic)
        return file
    }

    /// Hands over every waiting request, oldest first. The files are deleted afterwards, including unreadable ones.
    func receive(_ save: ([Request]) -> Void) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { return }
        save(files.compactMap { file in
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Request.self, from: $0) }
        })
        for file in files { try? FileManager.default.removeItem(at: file) }
    }
}

extension AutomationConfiguration {
    /// Merge a settings draft with any CLI update received while the editor was open.
    /// Return the conflicting version without changing the saved rule.
    mutating func saveCustomAgent(_ draft: CustomAgentRule, original: CustomAgentRule?) -> CustomAgentRule? {
        guard let index = customAgents.firstIndex(where: { $0.id == draft.id }) else {
            customAgents.append(draft)
            return nil
        }
        guard let original else {
            customAgents[index] = draft
            return nil
        }
        var current = customAgents[index]
        if draft.script != original.script {
            guard current.script == original.script || current.script == draft.script else { return current }
            current.script = draft.script
        }
        if draft.name != original.name { current.name = draft.name }
        customAgents[index] = current
        return nil
    }

    func customAgent(named name: String) -> CustomAgentRule? {
        customAgents.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// Adds an agent, or replaces the script of the one with the same name. Returns false if either field is empty.
    @discardableResult
    mutating func setCustomAgent(name: String, script: String) -> Bool {
        guard let valid = CustomAgentRule.validated(name: name, script: script) else { return false }
        if let existing = customAgent(named: valid.name), let index = customAgents.firstIndex(where: { $0.id == existing.id }) {
            customAgents[index].script = valid.script
        } else {
            customAgents.append(CustomAgentRule(name: valid.name, script: valid.script))
        }
        return true
    }
}
