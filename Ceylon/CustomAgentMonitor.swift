import Foundation

/// Runs each custom agent's script on a schedule, separately from the process scan so a slow script can't stall other rules.
@MainActor
final class CustomAgentMonitor {
    private struct Entry {
        var script: String
        var runID: UUID?
        var lastStarted: TimeInterval?
        /// Nil until the script's first result.
        var working: Bool?
        var failure: String?
    }

    var onUpdate: (() -> Void)?

    private var entries: [UUID: Entry] = [:]
    private let run: @Sendable (String) async -> CustomAgentResult
    private let uptime: () -> TimeInterval

    init(run: @escaping @Sendable (String) async -> CustomAgentResult = { await CustomAgentScript.run($0) },
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.run = run
        self.uptime = uptime
    }

    var isWaitingForFirstResult: Bool { entries.values.contains { $0.working == nil } }
    var failures: [UUID: String] { entries.compactMapValues(\.failure) }
    func isWorking(_ id: UUID) -> Bool { entries[id]?.working == true }

    func update(rules: [CustomAgentRule]) {
        let previous = entries
        entries = Dictionary(rules.map { rule in
            // An edited script starts over; its earlier result says nothing about the new one.
            let entry = previous[rule.id].flatMap { $0.script == rule.script ? $0 : nil }
            return (rule.id, entry ?? Entry(script: rule.script))
        }, uniquingKeysWith: { first, _ in first })
    }

    func runDueScripts() {
        let now = uptime()
        for (id, entry) in entries where entry.runID == nil {
            if let started = entry.lastStarted, now - started < CustomAgentScript.interval { continue }
            let runID = UUID()
            entries[id]?.runID = runID
            entries[id]?.lastStarted = now
            Task { [weak self, run] in
                let result = await run(entry.script)
                self?.finish(id, runID: runID, result: result)
            }
        }
    }

    private func finish(_ id: UUID, runID: UUID, result: CustomAgentResult) {
        // The rule may have been edited, turned off, or removed while its script ran.
        guard var entry = entries[id], entry.runID == runID else { return }
        entry.runID = nil
        if case .failed(let message) = result {
            if entry.failure != message { Log.automation.error("Custom agent script failed: \(Log.english(message), privacy: .public)") }
            // One bad run doesn't end a hold. A second in a row does.
            entry.working = entry.working == true && entry.failure == nil
            entry.failure = message
        } else {
            entry.working = result == .working
            entry.failure = nil
        }
        entries[id] = entry
        onUpdate?()
    }
}
