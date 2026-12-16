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
        case .heatProtection: "Cooling down"
        case .lowBattery: "Low battery"
        case .powerAdapterRequired: "Power required"
        }
    }

    func detail(hasActiveSession: Bool) -> String {
        guard hasActiveSession else {
            switch self {
            case .heatProtection: return "Cool down before starting"
            case .lowBattery, .powerAdapterRequired: return "Connect power to start"
            }
        }
        return switch self {
        case .heatProtection: "Keep-awake paused"
        case .lowBattery, .powerAdapterRequired: "Connect power to resume"
        }
    }

    var automationStatus: String {
        switch self {
        case .heatProtection: "Paused by Heat Protection"
        case .lowBattery: "Paused for low battery"
        case .powerAdapterRequired: "Waiting for power adapter"
        }
    }

    var startHelp: String {
        switch self {
        case .heatProtection: "Your Mac needs to cool before starting a session."
        case .lowBattery: "Connect a power adapter or change the battery limit in Advanced settings."
        case .powerAdapterRequired: "Connect a power adapter or turn off power-adapter-only operation in Advanced settings."
        }
    }
}

struct PowerProtectionPolicy {
    var powerAdapterOnly: Bool
    var lowBatteryProtectionEnabled: Bool
    var lowBatteryThreshold: LowBatteryThreshold

    func pauseReason(for state: PowerSourceState) -> KeepAwakePauseReason? {
        if powerAdapterOnly && state.source != .powerAdapter { return .powerAdapterRequired }
        if lowBatteryProtectionEnabled, state.source == .battery,
           let percentage = state.batteryPercentage, (0...100).contains(percentage),
           percentage <= lowBatteryThreshold.rawValue {
            return .lowBattery
        }
        return nil
    }
}
