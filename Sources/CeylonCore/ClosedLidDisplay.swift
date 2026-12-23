import Foundation

enum OnlineDisplays {
    case builtInOnly, externalOnly, both, unknown

    var hasBuiltIn: Bool { self == .builtInOnly || self == .both }
    var hasExternal: Bool { self == .externalOnly || self == .both }
}

protocol DisplayBrightness: AnyObject {
    var onlineDisplays: OnlineDisplays { get }
    func brightness() throws -> Float
    func setBrightness(_ value: Float) throws
}

struct ClosedLidDisplayPolicy {
    let shouldDim: Bool
    let keepDisplayOn: Bool

    init(isAwake: Bool, closedLidEnabled: Bool, isLidClosed: Bool,
         keepDisplayOn: Bool, displays: OnlineDisplays = .builtInOnly) {
        // User activity and display sleep assertions affect the whole desktop. Never force
        // them during docking, even if the built-in panel is still reported online.
        shouldDim = isAwake && closedLidEnabled && isLidClosed && displays == .builtInOnly
        // Sleeping the display can lock the session. Keep it awake behind a dark backlight.
        self.keepDisplayOn = isAwake && (keepDisplayOn || shouldDim)
    }

    static func shouldSleepWhenHoldEnds(isLidClosed: Bool, closingCausesSleep: Bool,
                                        displays: OnlineDisplays, power: PowerSourceState.Source) -> Bool {
        guard displays != .unknown, power != .unknown else { return false }
        // Apple silicon can keep AppleClamshellCausesSleep true in clamshell mode with an external display on power.
        return isLidClosed && closingCausesSleep && !(displays.hasExternal && power == .powerAdapter)
    }
}

final class ClosedLidDisplay {
    static let defaultsKey = "closedLidOriginalBrightness"

    private let display: DisplayBrightness
    private let defaults: UserDefaults?
    // Persisted so a crash or force quit with the lid closed can't leave the panel dark.
    private var originalBrightness: Float? {
        didSet {
            if let originalBrightness { defaults?.set(originalBrightness, forKey: Self.defaultsKey) }
            else { defaults?.removeObject(forKey: Self.defaultsKey) }
        }
    }

    init(display: DisplayBrightness, defaults: UserDefaults? = nil) {
        self.display = display
        self.defaults = defaults
        if let saved = (defaults?.object(forKey: Self.defaultsKey) as? NSNumber)?.floatValue {
            if saved.isFinite, (0...1).contains(saved) { originalBrightness = saved }
            else { defaults?.removeObject(forKey: Self.defaultsKey) }
        }
    }

    var onlineDisplays: OnlineDisplays { display.onlineDisplays }

    /// True when a previous session dimmed the display and didn't restore it.
    var hasPendingRestore: Bool { originalBrightness != nil }

    func setDimmed(_ dimmed: Bool) throws {
        if dimmed {
            guard display.onlineDisplays == .builtInOnly else { return }
            if originalBrightness == nil { originalBrightness = try display.brightness() }
            // Reapply on reconciliation in case macOS has adjusted the backlight.
            try display.setBrightness(0)
        } else if let originalBrightness {
            // Keep the saved brightness until the panel comes back online (e.g. after clamshell mode).
            guard display.onlineDisplays.hasBuiltIn else { return }
            try display.setBrightness(originalBrightness)
            self.originalBrightness = nil
        }
    }

    deinit { try? setDimmed(false) }
}
