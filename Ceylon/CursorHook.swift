import Foundation

enum CursorHook {
    static func run() {
        // The response never changes tool permissions or prompt contents.
        var response = "{}"
        defer { print(response) }
        var data = Data()
        while let chunk = try? FileHandle.standardInput.read(upToCount: 65_536), !chunk.isEmpty {
            guard data.count + chunk.count <= 8 * 1_024 * 1_024 else { return }
            data.append(chunk)
        }
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = payload["hook_event_name"] as? String,
              let working = CursorActivityEvent.working(event, payload: payload) else { return }
        if event == "beforeSubmitPrompt" { response = "{\"continue\":true}" }
        guard let session = (payload["conversation_id"] ?? payload["session_id"]) as? String,
              let processes = try? ProcessSnapshot.capture() else { return }
        let owners = Dictionary(processes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var current = getppid()
        var owner: RunningProcessInfo?
        var seen = Set<Int32>()
        while current > 1, seen.insert(current).inserted, let process = owners[current] {
            if let agent = process.codingAgent, [.cursorCLI, .cursorDesktop].contains(agent) { owner = process }
            current = process.parentID
        }
        guard let owner, let started = ProcessSnapshot.startTime(for: owner.id) else { return }
        let store = AgentSignalStore()
        if event == "sessionEnd" { store.endCursorSession(session, pid: owner.id); return }
        let generation = payload["generation_id"] as? String ?? "current"
        try? store.write(AgentSignal(family: "cursor", session: session + "/" + generation,
                                    pid: owner.id, startedAt: started, updatedAt: Date().timeIntervalSince1970,
                                    working: working))
    }
}
