import Foundation

protocol SleepSettings: AnyObject {
    func isSleepDisabled() throws -> Bool
    func setSleepDisabled(_ disabled: Bool) throws
}

protocol SleepJournal: AnyObject {
    func load() throws -> Bool?
    func save(original: Bool) throws
    func clear() throws
}

/// A renewable lease bounds the system-wide override even if the app disappears.
/// The original value is journaled before changing it, including across helper crashes.
final class SleepLease {
    private let duration: TimeInterval
    private let settings: SleepSettings
    private let journal: SleepJournal
    private(set) var expiresAt: Date?

    init(settings: SleepSettings, journal: SleepJournal, duration: TimeInterval = 45) {
        self.duration = duration
        self.settings = settings
        self.journal = journal
    }

    func recover() throws {
        guard let original = try journal.load() else { return }
        try settings.setSleepDisabled(original)
        try journal.clear()
        expiresAt = nil
    }

    func renew(now: Date) throws {
        if expiresAt == nil {
            // Preserve any incomplete recovery rather than overwriting its journal.
            try recover()
            try journal.save(original: settings.isSleepDisabled())
        }
        do {
            try settings.setSleepDisabled(true)
            expiresAt = now.addingTimeInterval(duration)
        } catch {
            // A failed refresh must not revoke a lease that still has time remaining.
            if expiresAt == nil { try? recover() }
            throw error
        }
    }

    func stop() throws { try recover() }

    /// True while a journaled original setting still needs restoring, or the journal can't be read.
    var hasPendingRestore: Bool {
        do { return try journal.load() != nil } catch { return true }
    }

    func expire(now: Date) throws {
        if let expiresAt, now >= expiresAt { try stop() }
    }
}
