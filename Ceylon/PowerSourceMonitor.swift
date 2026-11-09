import Foundation
import IOKit.ps

/// Power-source notifications avoid a separate battery polling timer.
final class PowerSourceMonitor {
    private var source: CFRunLoopSource?
    private let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerSourceMonitor>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [changed = monitor.changed] in changed() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    static func currentState() -> PowerSourceState {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerSourceState(source: .unknown)
        }
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let source: PowerSourceState.Source
        switch type {
        case kIOPSACPowerValue: source = .powerAdapter
        case kIOPSBatteryPowerValue: source = .battery
        case kIOPMUPSPowerKey: source = .ups
        default: source = .unknown
        }
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for handle in sources {
            guard let description = IOPSGetPowerSourceDescription(info, handle)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Double,
                  let maximum = description[kIOPSMaxCapacityKey] as? Double,
                  current.isFinite, maximum.isFinite, current >= 0, maximum > 0 else { continue }
            let percentage = Int(min(100, current / maximum * 100))
            return PowerSourceState(source: source, batteryPercentage: percentage)
        }
        return PowerSourceState(source: source)
    }

    deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
    }
}
