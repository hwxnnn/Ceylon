import XCTest
@testable import CeylonCore

final class ClosedLidDisplayTests: XCTestCase {
    func testClosedLidKeepsDisplayAwakeEvenWhenKeepDisplayOnIsOff() {
        let policy = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: true,
                                            isLidClosed: true, keepDisplayOn: false)
        XCTAssertTrue(policy.shouldDim)
        XCTAssertTrue(policy.keepDisplayOn)
    }

    func testOpeningLidResumesDisplayPreference() {
        for keepOn in [false, true] {
            let policy = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: true,
                                                isLidClosed: false, keepDisplayOn: keepOn)
            XCTAssertFalse(policy.shouldDim)
            XCTAssertEqual(policy.keepDisplayOn, keepOn)
        }
    }

    func testDisabledClosedLidModeDoesNotDimOrOverrideDisplayPreference() {
        let policy = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: false,
                                            isLidClosed: true, keepDisplayOn: false)
        XCTAssertFalse(policy.shouldDim)
        XCTAssertFalse(policy.keepDisplayOn)
    }

    func testEndingSessionReleasesDisplayRegardlessOfPreferences() {
        let policy = ClosedLidDisplayPolicy(isAwake: false, closedLidEnabled: true,
                                            isLidClosed: true, keepDisplayOn: true)
        XCTAssertFalse(policy.shouldDim)
        XCTAssertFalse(policy.keepDisplayOn)
    }

    func testOfflineBuiltInDisplayInClamshellModeDoesNotDimOrOverrideDisplayPreference() {
        for keepOn in [false, true] {
            let policy = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: true,
                                                isLidClosed: true, keepDisplayOn: keepOn,
                                                displays: .externalOnly)
            XCTAssertFalse(policy.shouldDim)
            XCTAssertEqual(policy.keepDisplayOn, keepOn)
        }
    }

    func testDockingAndFailedQueriesRespectDisplayPreference() {
        for displays in [OnlineDisplays.both, .externalOnly, .unknown] {
            for keepOn in [false, true] {
                let policy = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: true, isLidClosed: true,
                                                    keepDisplayOn: keepOn, displays: displays)
                XCTAssertFalse(policy.shouldDim)
                XCTAssertEqual(policy.keepDisplayOn, keepOn)
            }
            for power in [PowerSourceState.Source.powerAdapter, .unknown] {
                XCTAssertFalse(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
                    isLidClosed: true, closingCausesSleep: true, displays: displays, power: power
                ))
            }
        }
        XCTAssertFalse(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: true, closingCausesSleep: true, displays: .unknown, power: .battery
        ))
    }

    func testSleepWhenHoldEndsSkipsClamshellModeWithExternalDisplayOnPower() {
        XCTAssertFalse(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: true, closingCausesSleep: true, displays: .externalOnly, power: .powerAdapter
        ))
        XCTAssertTrue(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: true, closingCausesSleep: true, displays: .externalOnly, power: .battery
        ))
        XCTAssertTrue(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: true, closingCausesSleep: true, displays: .builtInOnly, power: .powerAdapter
        ))
        XCTAssertFalse(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: true, closingCausesSleep: false, displays: .builtInOnly, power: .battery
        ))
        XCTAssertFalse(ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: false, closingCausesSleep: true, displays: .builtInOnly, power: .battery
        ))
    }

    func testReconciliationKeepsBrightnessZeroAndRestoresOriginalOnlyOnce() throws {
        let brightness = FakeBrightness(value: 0.65)
        let display = ClosedLidDisplay(display: brightness)
        try display.setDimmed(true)
        XCTAssertEqual(brightness.value, 0)
        brightness.value = 0.2 // An automatic backlight adjustment must not replace the saved value.
        try display.setDimmed(true)
        XCTAssertEqual(brightness.value, 0)
        XCTAssertEqual(brightness.reads, 1)
        try display.setDimmed(false)
        XCTAssertEqual(brightness.value, 0.65)
        let writes = brightness.writes
        try display.setDimmed(false)
        XCTAssertEqual(brightness.writes, writes)
    }

    func testNextLidClosureCapturesNewBrightness() throws {
        let brightness = FakeBrightness(value: 0.65)
        let display = ClosedLidDisplay(display: brightness)
        try display.setDimmed(true)
        try display.setDimmed(false)
        brightness.value = 0.4
        try display.setDimmed(true)
        try display.setDimmed(false)
        XCTAssertEqual(brightness.value, 0.4)
    }

    func testAlreadyZeroBrightnessIsRestoredToZero() throws {
        let brightness = FakeBrightness(value: 0)
        let display = ClosedLidDisplay(display: brightness)
        try display.setDimmed(true)
        try display.setDimmed(false)
        XCTAssertEqual(brightness.value, 0)
        XCTAssertEqual(brightness.writes, [0, 0])
    }

    func testReadFailureDoesNotChangeBrightness() {
        let brightness = FakeBrightness(value: 0.65)
        brightness.failReads = true
        let display = ClosedLidDisplay(display: brightness)
        XCTAssertThrowsError(try display.setDimmed(true))
        XCTAssertTrue(brightness.writes.isEmpty)
    }

    func testRestorationFailureRetainsOriginalForRetry() throws {
        let brightness = FakeBrightness(value: 0.65)
        let display = ClosedLidDisplay(display: brightness)
        try display.setDimmed(true)
        brightness.failWrites = true
        XCTAssertThrowsError(try display.setDimmed(false))
        brightness.failWrites = false
        try display.setDimmed(false)
        XCTAssertEqual(brightness.value, 0.65)
    }

    func testDimmingFailureRetainsOriginalForRecovery() throws {
        let brightness = FakeBrightness(value: 0.65)
        let display = ClosedLidDisplay(display: brightness)
        brightness.failWrites = true
        XCTAssertThrowsError(try display.setDimmed(true))
        brightness.failWrites = false
        try display.setDimmed(false)
        XCTAssertEqual(brightness.writes, [0.65])
    }

    func testDeinitRestoresBrightness() throws {
        let brightness = FakeBrightness(value: 0.65)
        var display: ClosedLidDisplay? = ClosedLidDisplay(display: brightness)
        try display?.setDimmed(true)
        display = nil
        XCTAssertEqual(brightness.value, 0.65)
    }

    func testBrightnessIsRestoredAfterAnUncleanExit() throws {
        let suite = "CeylonTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let brightness = FakeBrightness(value: 0.65)
        let crashed = ClosedLidDisplay(display: brightness, defaults: defaults)
        try crashed.setDimmed(true)
        // Simulate the process dying without running deinit.
        let relaunched = ClosedLidDisplay(display: brightness, defaults: defaults)
        XCTAssertTrue(relaunched.hasPendingRestore)
        try relaunched.setDimmed(false)
        XCTAssertEqual(brightness.value, 0.65)
        XCTAssertFalse(ClosedLidDisplay(display: brightness, defaults: defaults).hasPendingRestore)
        withExtendedLifetime(crashed) {}
    }

    func testOfflineBuiltInDisplaySkipsDimmingWithoutError() throws {
        let brightness = FakeBrightness(value: 0.65)
        brightness.isOnline = false
        brightness.failReads = true
        brightness.failWrites = true
        let display = ClosedLidDisplay(display: brightness)
        try display.setDimmed(true)
        XCTAssertEqual(brightness.reads, 0)
        XCTAssertTrue(brightness.writes.isEmpty)
        XCTAssertFalse(display.hasPendingRestore)
    }

    func testRestorationWaitsUntilBuiltInDisplayReturnsOnline() throws {
        let brightness = FakeBrightness(value: 0.65)
        let display = ClosedLidDisplay(display: brightness)
        try display.setDimmed(true)
        XCTAssertEqual(brightness.value, 0)
        brightness.isOnline = false
        brightness.failWrites = true
        try display.setDimmed(false)
        XCTAssertTrue(display.hasPendingRestore)
        XCTAssertEqual(brightness.writes, [0])
        brightness.isOnline = true
        brightness.failWrites = false
        try display.setDimmed(false)
        XCTAssertFalse(display.hasPendingRestore)
        XCTAssertEqual(brightness.value, 0.65)
    }
}

private final class FakeBrightness: DisplayBrightness {
    var value: Float
    var isOnline = true
    var onlineDisplays: OnlineDisplays { isOnline ? .builtInOnly : .externalOnly }
    var reads = 0
    var writes: [Float] = []
    var failReads = false
    var failWrites = false

    init(value: Float) { self.value = value }

    func brightness() throws -> Float {
        if failReads { throw NSError(domain: "FakeBrightness", code: 1) }
        reads += 1
        return value
    }

    func setBrightness(_ value: Float) throws {
        if failWrites { throw NSError(domain: "FakeBrightness", code: 2) }
        writes.append(value)
        self.value = value
    }
}
