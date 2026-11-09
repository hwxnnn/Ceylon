import Foundation

protocol DisplayBrightness: AnyObject {
    func brightness() throws -> Float
    func setBrightness(_ value: Float) throws
}

struct ClosedLidDisplayPolicy {
    let shouldDim: Bool
    let keepDisplayOn: Bool

    init(isAwake: Bool, closedLidEnabled: Bool, isLidClosed: Bool, keepDisplayOn: Bool) {
        shouldDim = isAwake && closedLidEnabled && isLidClosed
        // Sleeping the display can lock the session. Keep it awake behind a dark backlight.
        self.keepDisplayOn = isAwake && (keepDisplayOn || shouldDim)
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

    /// True when a previous session dimmed the display and didn't restore it.
    var hasPendingRestore: Bool { originalBrightness != nil }

    func setDimmed(_ dimmed: Bool) throws {
        if dimmed {
            if originalBrightness == nil { originalBrightness = try display.brightness() }
            // Reapply on reconciliation in case macOS has adjusted the backlight.
            try display.setBrightness(0)
        } else if let originalBrightness {
            try display.setBrightness(originalBrightness)
            self.originalBrightness = nil
        }
    }

    deinit { try? setDimmed(false) }
}
