import Foundation

protocol SleepSettings: AnyObject {
    /// Throws when the setting can't be read, so a lease never saves a guess as the original.
    func isSleepDisabled() throws -> Bool
    func setSleepDisabled(_ disabled: Bool) throws
}

protocol SleepJournal: AnyObject {
    func load() throws -> Bool?
    func save(original: Bool) throws
    func clear() throws
}

/// Reads the system-wide sleep setting from the output of `pmset -g`.
enum PmsetOutput {
    /// macOS leaves SleepDisabled out until something sets it, and sleep is allowed until then.
    /// Nil means the output is malformed or cut short, so the setting is unknown.
    static func isSleepDisabled(in output: String) -> Bool? {
        let lines = output.split(separator: "\n")
        let reported = lines.map { $0.split(whereSeparator: \.isWhitespace) }
            .filter { $0.first?.hasPrefix("SleepDisabled") == true }
        if !reported.isEmpty {
            guard reported.count == 1 else { return nil }
            switch reported[0] {
            case ["SleepDisabled", "0"]: return false
            case ["SleepDisabled", "1"]: return true
            default: return nil
            }
        }
        // System-wide preferences precede the active settings. Require a recognizable
        // active setting before treating an omitted override as the macOS default.
        guard let heading = lines.firstIndex(of: "Currently in use:") else { return nil }
        for line in lines.suffix(from: heading + 1) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count >= 2, ["sleep", "displaysleep", "disksleep", "standby"].contains(fields[0]),
               UInt(fields[1]) != nil { return false }
        }
        return nil
    }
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
