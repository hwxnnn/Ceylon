import Foundation
import IOKit
import IOKit.pwr_mgt

/// Observe the root domain rather than polling or requesting input monitoring.
final class LidMonitor {
    private var port: IONotificationPortRef?
    private var notification: io_object_t = 0
    private var root: io_service_t = 0
    private var previousState: Bool?
    private let changed: @MainActor (Bool) -> Void

    init(changed: @escaping @MainActor (Bool) -> Void) {
        self.changed = changed
        root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, _, _ in
            guard let context else { return }
            Unmanaged<LidMonitor>.fromOpaque(context).takeUnretainedValue().readState()
        }, context, &notification)
        readState()
    }

    private func readState() {
        guard root != 0,
              let closed = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                                           kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool,
              closed != previousState else { return }
        previousState = closed
        Task { @MainActor [changed] in changed(closed) }
    }

    /// The lid state read directly from the power-management root domain.
    var isClosed: Bool { property("AppleClamshellState") ?? false }

    /// Whether macOS would sleep if the lid closed now. False in clamshell mode with an external display.
    var closingCausesSleep: Bool { property("AppleClamshellCausesSleep") ?? false }

    private func property(_ name: String) -> Bool? {
        guard root != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(root, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }

    deinit {
        if notification != 0 { IOObjectRelease(notification) }
        if let port { IONotificationPortDestroy(port) }
        if root != 0 { IOObjectRelease(root) }
    }
}
