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
    private let display: DisplayBrightness
    private var originalBrightness: Float?

    init(display: DisplayBrightness) { self.display = display }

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
