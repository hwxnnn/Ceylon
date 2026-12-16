import XCTest
@testable import CeylonCore

final class PowerProtectionTests: XCTestCase {
    func testMenuPauseDetailOnlyOffersToResumeActiveSessions() {
        for reason: KeepAwakePauseReason in [.lowBattery, .powerAdapterRequired] {
            XCTAssertEqual(reason.detail(hasActiveSession: false), "Connect power to start")
            XCTAssertEqual(reason.detail(hasActiveSession: true), "Connect power to resume")
        }
        XCTAssertEqual(KeepAwakePauseReason.heatProtection.detail(hasActiveSession: false), "Cool down before starting")
        XCTAssertEqual(KeepAwakePauseReason.heatProtection.detail(hasActiveSession: true), "Keep-awake paused")
    }

    func testBatteryLimitIncludesThresholdAndZeroButNotHigherCharge() {
        let policy = PowerProtectionPolicy(powerAdapterOnly: false, lowBatteryProtectionEnabled: true,
                                           lowBatteryThreshold: .twentyPercent)
        for percentage in [0, 10, 20] {
            XCTAssertEqual(policy.pauseReason(for: PowerSourceState(source: .battery, batteryPercentage: percentage)), .lowBattery)
        }
        XCTAssertNil(policy.pauseReason(for: PowerSourceState(source: .battery, batteryPercentage: 21)))
        XCTAssertNil(policy.pauseReason(for: PowerSourceState(source: .powerAdapter, batteryPercentage: 10)))
    }

    func testMissingOrInvalidBatteryReadingsAndUPSDoNotTriggerBatteryLimit() {
        let policy = PowerProtectionPolicy(powerAdapterOnly: false, lowBatteryProtectionEnabled: true,
                                           lowBatteryThreshold: .thirtyPercent)
        for state in [PowerSourceState(source: .battery),
                      PowerSourceState(source: .battery, batteryPercentage: -1),
                      PowerSourceState(source: .battery, batteryPercentage: 101),
                      PowerSourceState(source: .ups, batteryPercentage: 10),
                      PowerSourceState(source: .unknown)] {
            XCTAssertNil(policy.pauseReason(for: state))
        }
    }

    func testPowerAdapterOnlyRequiresKnownUnlimitedPowerAndTakesPrecedence() {
        let policy = PowerProtectionPolicy(powerAdapterOnly: true, lowBatteryProtectionEnabled: true,
                                           lowBatteryThreshold: .twentyPercent)
        for source in [PowerSourceState.Source.battery, .ups, .unknown] {
            XCTAssertEqual(policy.pauseReason(for: PowerSourceState(source: source, batteryPercentage: 10)), .powerAdapterRequired)
        }
        XCTAssertNil(policy.pauseReason(for: PowerSourceState(source: .powerAdapter, batteryPercentage: 0)))
    }

    func testDisabledProtectionAndEverySupportedThreshold() {
        var policy = PowerProtectionPolicy(powerAdapterOnly: false, lowBatteryProtectionEnabled: false,
                                           lowBatteryThreshold: .twentyPercent)
        XCTAssertNil(policy.pauseReason(for: PowerSourceState(source: .battery, batteryPercentage: 0)))
        policy.lowBatteryProtectionEnabled = true
        for threshold in LowBatteryThreshold.allCases {
            policy.lowBatteryThreshold = threshold
            XCTAssertEqual(policy.pauseReason(for: PowerSourceState(source: .battery, batteryPercentage: threshold.rawValue)), .lowBattery)
            XCTAssertNil(policy.pauseReason(for: PowerSourceState(source: .battery, batteryPercentage: threshold.rawValue + 1)))
        }
    }

    func testCountdownRoundsUpAndStopsAtZero() {
        let now = Date(timeIntervalSince1970: 1_000)
        for (remaining, expected) in [(-1.0, "0:00"), (0, "0:00"), (0.1, "0:01"),
                                     (60, "1:00"), (3599, "59:59"), (3600, "1:00:00"), (7200, "2:00:00")] {
            XCTAssertEqual(SessionDuration.countdown(to: now.addingTimeInterval(remaining), at: now), expected)
        }
    }
}
