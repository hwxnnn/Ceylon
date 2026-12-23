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

    var onlineDisplays: OnlineDisplays {
        guard let displays = displayIDs() else { return .unknown }
        let builtIns = displays.filter { CGDisplayIsBuiltin($0) != 0 }
        if builtIns.isEmpty { return .externalOnly }
        return builtIns.count == displays.count ? .builtInOnly : .both
    }

    func brightness() throws -> Float {
        guard let framework, let symbol = dlsym(framework, "DisplayServicesGetBrightness"),
              let display = builtInDisplay() else { throw failure() }
        let getBrightness = unsafeBitCast(symbol, to: GetBrightness.self)
        var value: Float = 0
        guard getBrightness(display, &value) == 0, value.isFinite, (0...1).contains(value) else {
            throw failure()
        }
        return value
    }

    func setBrightness(_ value: Float) throws {
        guard let framework, let symbol = dlsym(framework, "DisplayServicesSetBrightness"),
              let display = builtInDisplay() else { throw failure() }
        let setBrightness = unsafeBitCast(symbol, to: SetBrightness.self)
        guard setBrightness(display, value) == 0 else { throw failure() }
    }

    private func builtInDisplay() -> CGDirectDisplayID? {
        displayIDs()?.first { CGDisplayIsBuiltin($0) != 0 }
    }

    private func displayIDs() -> [CGDirectDisplayID]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        // One spare slot lets us detect an added monitor instead of using a truncated list.
        let expected = count
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(expected) + 1)
        guard CGGetOnlineDisplayList(expected + 1, &displays, &count) == .success, count == expected else { return nil }
        return Array(displays.prefix(Int(count)))
    }

    private func failure() -> Error {
        NSError(domain: "Ceylon.Display", code: 1, userInfo: [
            NSLocalizedDescriptionKey: String(localized: "macOS couldn’t adjust the built-in display brightness for closed-lid mode.")
        ])
    }

    deinit { if let framework { dlclose(framework) } }
}
