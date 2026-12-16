import Foundation

enum SessionDuration: Int, CaseIterable, Identifiable {
    case automatic = -1
    case indefinitely = 0
    case fifteenMinutes = 900
    case thirtyMinutes = 1800
    case oneHour = 3600
    case twoHours = 7200

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .automatic: "Auto"
        case .indefinitely: "Until turned off"
        case .fifteenMinutes: "15 minutes"
        case .thirtyMinutes: "30 minutes"
        case .oneHour: "1 hour"
        case .twoHours: "2 hours"
        }
    }

    func deadline(from date: Date) -> Date? {
        rawValue > 0 ? date.addingTimeInterval(TimeInterval(rawValue)) : nil
    }

    static func countdown(to deadline: Date, at now: Date) -> String {
        let seconds = max(0, Int(ceil(deadline.timeIntervalSince(now))))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// What a timed session does when its countdown reaches zero.
enum CountdownEndAction: String, CaseIterable, Identifiable {
    case setToAuto
    case sleep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setToAuto: "Set to Auto"
        case .sleep: "Go to sleep"
        }
    }
}
