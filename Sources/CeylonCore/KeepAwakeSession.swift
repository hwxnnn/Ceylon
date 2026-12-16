import Foundation

/// The selected duration controls a single user-started session.
struct KeepAwakeSession {
    private(set) var duration: SessionDuration?
    private(set) var manualDeadline: Date?
    private(set) var hasAutomaticMatch = false
    private(set) var automaticDeadline: Date?
    private(set) var automaticHandoffDeadline: Date?
    private var lastMatchEndedAt: Date?

    var isAutomatic: Bool { duration == .automatic }
    var isManual: Bool { duration != nil && !isAutomatic }

    mutating func setDuration(_ duration: SessionDuration?, now: Date) {
        if duration != self.duration { clear() }
        self.duration = duration
        manualDeadline = duration?.deadline(from: now)
    }

    /// Let a running hold survive until the first Auto scan, but never wait indefinitely.
    mutating func finishCountdown(action: CountdownEndAction, now: Date, waitForScan: Bool) -> Bool {
        guard let manualDeadline, now >= manualDeadline else { return false }
        setDuration(action == .setToAuto ? .automatic : nil, now: now)
        if isAutomatic && waitForScan {
            automaticHandoffDeadline = now.addingTimeInterval(5)
        }
        return true
    }

    mutating func expireAutomaticTimers(at now: Date) {
        if let automaticHandoffDeadline, automaticHandoffDeadline <= now {
            self.automaticHandoffDeadline = nil
        }
        if let automaticDeadline, automaticDeadline <= now {
            self.automaticDeadline = nil
            lastMatchEndedAt = nil
        }
    }

    mutating func updateAutomatic(hasMatch: Bool, enabled: Bool, grace: AutomationGracePeriod, now: Date,
                                  completedScan: Bool = true) {
        expireAutomaticTimers(at: now)
        if completedScan || !enabled { automaticHandoffDeadline = nil }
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
            if grace == .immediately { lastMatchEndedAt = nil }
            else if hasAutomaticMatch { lastMatchEndedAt = now }
            hasAutomaticMatch = false
            automaticDeadline = lastMatchEndedAt?.addingTimeInterval(TimeInterval(grace.rawValue))
            expireAutomaticTimers(at: now)
        }
    }

    func isAutomatic(at now: Date) -> Bool {
        isAutomatic && (hasAutomaticMatch || automaticDeadline.map { $0 > now } == true
                        || automaticHandoffDeadline.map { $0 > now } == true)
    }

    func isAwake(at now: Date) -> Bool {
        (isManual && (manualDeadline.map { $0 > now } ?? true)) || isAutomatic(at: now)
    }

    mutating func clear() { self = KeepAwakeSession() }
}
