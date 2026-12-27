import Foundation

struct PowerSourceState: Equatable {
    enum Source { case powerAdapter, battery, ups, unknown }

    var source: Source
    var batteryPercentage: Int?
}

enum LowBatteryThreshold: Int, CaseIterable, Identifiable {
    case tenPercent = 10
    case twentyPercent = 20
    case thirtyPercent = 30

    var id: Int { rawValue }
    var title: String { "\(rawValue)%" }
}

enum KeepAwakePauseReason {
    case heatProtection, lowBattery, powerAdapterRequired

    var title: String {
        switch self {
        case .heatProtection: String(localized: "Too hot.")
        case .lowBattery: String(localized: "Low battery")
        case .powerAdapterRequired: String(localized: "Power required")
        }
    }

    var detail: String {
        switch self {
        case .heatProtection: String(localized: "Waiting for your Mac to cool down.")
        case .lowBattery, .powerAdapterRequired: String(localized: "Connect power to keep awake")
        }
    }

    var automationStatus: String {
        switch self {
        case .heatProtection: String(localized: "Paused by Heat Protection")
        case .lowBattery: String(localized: "Paused for low battery")
        case .powerAdapterRequired: String(localized: "Waiting for power adapter")
        }
    }

    var startHelp: String {
        switch self {
        case .heatProtection: String(localized: "Your Mac needs to cool before starting a session.")
        case .lowBattery: String(localized: "Connect a power adapter or change the battery limit in Advanced settings.")
        case .powerAdapterRequired: String(localized: "Connect a power adapter or turn off power-adapter-only operation in Advanced settings.")
        }
    }
}

struct PowerProtectionPolicy {
    var powerAdapterOnly: Bool
    var lowBatteryProtectionEnabled: Bool
    var lowBatteryThreshold: LowBatteryThreshold

    func pauseReason(for state: PowerSourceState) -> KeepAwakePauseReason? {
        // Checked first, since it's the more urgent of the two.
        if lowBatteryProtectionEnabled, state.source == .battery,
           let percentage = state.batteryPercentage, (0...100).contains(percentage),
           percentage <= lowBatteryThreshold.rawValue {
            return .lowBattery
        }
        if powerAdapterOnly && state.source != .powerAdapter { return .powerAdapterRequired }
        return nil
    }
}
