import Foundation

/// Manual and automatic requests are independent owners of the same power assertion.
struct KeepAwakeSession {
    private(set) var isManual = false
    private(set) var manualDeadline: Date?
    private(set) var hasAutomaticMatch = false
    private(set) var automaticDeadline: Date?
    private var lastMatchEndedAt: Date?

    mutating func setManual(_ enabled: Bool, duration: SessionDuration, now: Date) {
        isManual = enabled
        manualDeadline = enabled ? duration.deadline(from: now) : nil
    }

    mutating func updateAutomatic(hasMatch: Bool, enabled: Bool, grace: AutomationGracePeriod, now: Date) {
        guard enabled else {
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
            if hasAutomaticMatch { lastMatchEndedAt = now }
            hasAutomaticMatch = false
            automaticDeadline = grace == .immediately ? nil : lastMatchEndedAt?.addingTimeInterval(TimeInterval(grace.rawValue))
        }
    }

    func isAutomatic(at now: Date) -> Bool {
        hasAutomaticMatch || automaticDeadline.map { $0 > now } == true
    }

    func isAwake(at now: Date) -> Bool {
        (isManual && (manualDeadline.map { $0 > now } ?? true)) || isAutomatic(at: now)
    }

    mutating func clear() { self = KeepAwakeSession() }
}
