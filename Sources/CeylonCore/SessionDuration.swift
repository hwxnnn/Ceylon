import Foundation

/// Auto Mode, no limit, or a length of time in whole minutes. The raw value is what's saved, in seconds.
struct SessionDuration: RawRepresentable, Hashable, Identifiable {
    static let automatic = SessionDuration(seconds: -1)
    static let indefinitely = SessionDuration(seconds: 0)
    static let tenMinutes = SessionDuration(seconds: 600)
    static let fifteenMinutes = SessionDuration(seconds: 900)
    static let thirtyMinutes = SessionDuration(seconds: 1800)
    static let oneHour = SessionDuration(seconds: 3600)
    static let twoHours = SessionDuration(seconds: 7200)

    /// The times the menu offers until the user changes them.
    static let defaultTimes = [tenMinutes, thirtyMinutes, oneHour, twoHours]
    static let minuteRange = 1...1440

    let rawValue: Int
    var id: Int { rawValue }

    private init(seconds: Int) { rawValue = seconds }

    init?(rawValue: Int) {
        guard rawValue == -1 || rawValue == 0 || (rawValue % 60 == 0 && Self.minuteRange.contains(rawValue / 60)) else { return nil }
        self.rawValue = rawValue
    }

    init?(minutes: Int) {
        guard Self.minuteRange.contains(minutes) else { return nil }
        rawValue = minutes * 60
    }

    /// Reads what the user types: minutes alone, "1h 30m", "1.5 hours", "1:30", or "1시간 30분".
    init?(text: String) {
        // Swift's numeric parser expects ASCII even when a decimal digit matches the regex.
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().map { character in
            guard character.unicodeScalars.count == 1, character.unicodeScalars.first?.properties.numericType == .decimal,
                  let digit = character.wholeNumberValue else { return character }
            return Character(String(digit))
        })
        let minutes: Double
        if let match = text.wholeMatch(of: #/([0-9]{1,2}):([0-5][0-9])/#),
           let hours = Double(match.1), let remainder = Double(match.2) {
            minutes = hours * 60 + remainder
        } else if let match = text.wholeMatch(of: #/([0-9]{1,4})/#), let value = Double(match.1) {
            minutes = value
        } else if let match = text.wholeMatch(of: #/(?:([0-9]{1,2}(?:\.[0-9]{1,2})?)\s*(?:hours|hour|hrs|hr|h|시간))?\s*(?:([0-9]{1,4})\s*(?:minutes|minute|mins|min|m|분))?/#),
                  match.1 != nil || match.2 != nil,
                  let hours = Double(match.1 ?? "0"), let remainder = Double(match.2 ?? "0") {
            minutes = hours * 60 + remainder
        } else { return nil }
        self.init(minutes: Int(minutes.rounded()))
    }

    var isTimed: Bool { rawValue > 0 }

    var title: String {
        if self == .automatic { return String(localized: "Auto Mode") }
        if self == .indefinitely { return String(localized: "Until turned off") }
        return units(.wide)
    }

    /// Such as "1h 30m", which can also be typed back in.
    var fieldText: String { units(.narrow) }

    private func units(_ width: Duration.UnitsFormatStyle.UnitWidth) -> String {
        Duration.seconds(rawValue).formatted(.units(allowed: [.hours, .minutes], width: width))
    }

    /// The same in every language.
    var logName: String {
        self == .automatic ? "Auto Mode" : self == .indefinitely ? "until turned off" : "\(rawValue / 60) minutes"
    }

    func deadline(from date: Date) -> Date? {
        rawValue > 0 ? date.addingTimeInterval(TimeInterval(rawValue)) : nil
    }

    /// Whole seconds left, counting the current one. Allows for rounding when `now` falls exactly on a second.
    static func secondsLeft(until deadline: Date, at now: Date) -> Int {
        max(0, Int(ceil(deadline.timeIntervalSince(now) - 0.001)))
    }

    /// The last moment the seconds left changed. Clocks that tick from here all change together.
    static func lastTick(before deadline: Date, at now: Date) -> Date {
        deadline.addingTimeInterval(-TimeInterval(secondsLeft(until: deadline, at: now)))
    }

    static func countdown(to deadline: Date, at now: Date) -> String {
        let seconds = secondsLeft(until: deadline, at: now)
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// What a timed session does when its countdown reaches zero.
enum CountdownEndAction: String, CaseIterable, Identifiable {
    /// Hand the session to Auto Mode, which keeps the Mac awake only while a rule matches.
    case setToAuto
    /// End the session so the Mac sleeps on its normal schedule.
    case sleep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setToAuto: String(localized: "Set to Auto")
        case .sleep: String(localized: "Go to sleep")
        }
    }
}
