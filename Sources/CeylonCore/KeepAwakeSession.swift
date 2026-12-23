import Foundation

/// The selected duration controls a single user-started session.
struct KeepAwakeSession: Equatable {
    private(set) var duration: SessionDuration?
    private(set) var manualDeadline: Date?
    private(set) var hasAutomaticMatch = false
    private(set) var automaticDeadline: Date?
    private var lastMatchEndedAt: Date?

    var isAutomatic: Bool { duration == .automatic }
    var isManual: Bool { duration != nil && !isAutomatic }

    mutating func setDuration(_ duration: SessionDuration?, now: Date) {
        if duration != self.duration { clear() }
        self.duration = duration
        manualDeadline = duration?.deadline(from: now)
    }

    mutating func updateAutomatic(hasMatch: Bool, enabled: Bool, grace: AutomationGracePeriod, now: Date) {
        guard isAutomatic && enabled else {
            hasAutomaticMatch = false
            automaticDeadline = nil
            lastMatchEndedAt = nil
            return
        }
        if hasMatch {
            hasAutomaticMatch = true
            automaticDeadline = nil
            lastMatchEndedAt = nil
        } else {
            if hasAutomaticMatch {
                lastMatchEndedAt = now
            } else if automaticDeadline.map({ $0 <= now }) ?? true {
                // Editing the delay can adjust a pending release, never revive a finished one.
                lastMatchEndedAt = nil
            }
            hasAutomaticMatch = false
            automaticDeadline = grace == .immediately ? nil : lastMatchEndedAt?.addingTimeInterval(TimeInterval(grace.rawValue))
        }
    }

    func isAutomatic(at now: Date) -> Bool {
        isAutomatic && (hasAutomaticMatch || automaticDeadline.map { $0 > now } == true)
    }

    func isAwake(at now: Date) -> Bool {
        (isManual && (manualDeadline.map { $0 > now } ?? true)) || isAutomatic(at: now)
    }

    mutating func clear() { self = KeepAwakeSession() }
}
