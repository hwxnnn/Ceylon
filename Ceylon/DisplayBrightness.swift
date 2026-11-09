import CoreGraphics
import Darwin
import Foundation

/// DisplayServices controls the built-in backlight on both Apple silicon and Intel.
/// Resolve it at runtime so an unavailable macOS interface produces a recoverable error.
final class BuiltInDisplayBrightness: DisplayBrightness {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let framework = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL
    )
    private var displayID: CGDirectDisplayID?

    init() {
        // Cache while the panel is online; closing the lid can remove it from the display list.
        displayID = builtInDisplay()
    }

    func brightness() throws -> Float {
        guard let framework, let symbol = dlsym(framework, "DisplayServicesGetBrightness"),
              let display = displayID ?? builtInDisplay() else { throw failure() }
        displayID = display
        let getBrightness = unsafeBitCast(symbol, to: GetBrightness.self)
        var value: Float = 0
        guard getBrightness(display, &value) == 0, value.isFinite, (0...1).contains(value) else {
            throw failure()
        }
        return value
    }

    func setBrightness(_ value: Float) throws {
        guard let framework, let symbol = dlsym(framework, "DisplayServicesSetBrightness"),
              let display = displayID ?? builtInDisplay() else { throw failure() }
        displayID = display
        let setBrightness = unsafeBitCast(symbol, to: SetBrightness.self)
        guard setBrightness(display, value) == 0 else { throw failure() }
    }

    private func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    private func failure() -> Error {
        NSError(domain: "Ceylon.Display", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "macOS couldn’t adjust the built-in display brightness for closed-lid mode."
        ])
    }

    deinit { if let framework { dlclose(framework) } }
}
