import Foundation

/// The selected duration controls a single user-started session.
struct KeepAwakeSession: Equatable {
    private(set) var duration: SessionDuration?
    private(set) var manualDeadline: ContinuousClock.Instant?
    private(set) var hasAutomaticMatch = false
    private(set) var automaticDeadline: ContinuousClock.Instant?
    private var lastMatchEndedAt: ContinuousClock.Instant?

    /// Project elapsed time onto the calendar for display only. The clock may change during a session.
    func displayedDeadline(at now: ContinuousClock.Instant, wallTime: Date) -> Date? {
        guard let manualDeadline else { return nil }
        let remaining = (manualDeadline - now).components
        return wallTime.addingTimeInterval(Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
    }

    var isAutomatic: Bool { duration == .automatic }
    var isManual: Bool { duration != nil && !isAutomatic }

    mutating func setDuration(_ duration: SessionDuration?, now: ContinuousClock.Instant) {
        if duration != self.duration { clear() }
        self.duration = duration
        manualDeadline = duration.flatMap { $0.isTimed ? now + .seconds($0.rawValue) : nil }
    }

    mutating func updateAutomatic(hasMatch: Bool, enabled: Bool, grace: AutomationGracePeriod, now: ContinuousClock.Instant) {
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
            automaticDeadline = grace == .immediately ? nil : lastMatchEndedAt?.advanced(by: .seconds(grace.rawValue))
        }
    }

    func isAutomatic(at now: ContinuousClock.Instant) -> Bool {
        isAutomatic && (hasAutomaticMatch || automaticDeadline.map { $0 > now } == true)
    }

    func isAwake(at now: ContinuousClock.Instant) -> Bool {
        (isManual && (manualDeadline.map { $0 > now } ?? true)) || isAutomatic(at: now)
    }

    mutating func clear() { self = KeepAwakeSession() }
}
