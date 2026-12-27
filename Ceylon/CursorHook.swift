import Foundation

/// Lifecycle hooks run this executable with a flag; it records whether the agent is working and exits.
enum AgentHook {
    enum Source {
        case cursor, antigravity

        var family: String { self == .cursor ? "cursor" : "antigravity" }
        var agents: Set<CodingAgent> {
            self == .cursor ? [.cursorCLI, .cursorDesktop] : [.antigravityCLI, .antigravityDesktop]
        }
    }

    static func run(_ source: Source) {
        // The response never changes tool permissions, prompts, or whether the agent stops.
        var response = "{}"
        defer { print(response) }
        var data = Data()
        while let chunk = try? FileHandle.standardInput.read(upToCount: 65_536), !chunk.isEmpty {
            guard data.count + chunk.count <= 8 * 1_024 * 1_024 else { return }
            data.append(chunk)
        }
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let event: String
        let session: String
        let working: Bool
        switch source {
        case .cursor:
            guard let name = payload["hook_event_name"] as? String,
                  let state = CursorActivityEvent.working(name, payload: payload),
                  let id = (payload["conversation_id"] ?? payload["session_id"]) as? String else { return }
            if name == "beforeSubmitPrompt" { response = "{\"continue\":true}" }
            event = name; working = state
            session = id + "/" + (payload["generation_id"] as? String ?? "current")
        case .antigravity:
            guard let name = payload["hookEventName"] as? String,
                  let state = AntigravityActivityEvent.working(name, payload: payload),
                  let id = payload["conversationId"] as? String else { return }
            event = name; working = state; session = id
        }
        guard let processes = try? ProcessSnapshot.capture(includingLaunchPaths: false) else { return }
        let owners = Dictionary(processes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var current = getppid()
        var owner: RunningProcessInfo?
        var seen = Set<Int32>()
        while current > 1, seen.insert(current).inserted, let process = owners[current] {
            if let agent = process.codingAgent, source.agents.contains(agent) { owner = process }
            current = process.parentID
        }
        guard let owner, let started = ProcessSnapshot.startTime(for: owner.id) else { return }
        let store = AgentSignalStore()
        if source == .cursor && event == "sessionEnd" {
            store.endCursorSession(String(session.prefix(while: { $0 != "/" })), pid: owner.id)
            return
        }
        try? store.write(AgentSignal(family: source.family, session: session,
                                    pid: owner.id, startedAt: started, updatedAt: Date().timeIntervalSince1970,
                                    working: working))
    }
}
