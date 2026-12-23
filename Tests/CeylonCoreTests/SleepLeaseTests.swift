import XCTest
@testable import CeylonCore

final class SleepLeaseTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000)

    func testExpiryRestoresOriginalSettingAndClearsJournal() throws {
        let settings = FakeSettings()
        let journal = FakeJournal()
        let lease = SleepLease(settings: settings, journal: journal)
        try lease.renew(now: now)
        XCTAssertTrue(settings.disabled)
        XCTAssertEqual(journal.original, false)
        try lease.expire(now: now.addingTimeInterval(44))
        XCTAssertTrue(settings.disabled)
        try lease.expire(now: now.addingTimeInterval(45))
        XCTAssertFalse(settings.disabled)
        XCTAssertNil(journal.original)
        XCTAssertNil(lease.expiresAt)
    }

    func testRenewalPreservesOriginalAndExtendsLease() throws {
        let settings = FakeSettings()
        let journal = FakeJournal()
        let lease = SleepLease(settings: settings, journal: journal)
        try lease.renew(now: now)
        try lease.renew(now: now.addingTimeInterval(30))
        XCTAssertEqual(journal.original, false)
        try lease.expire(now: now.addingTimeInterval(45))
        XCTAssertTrue(settings.disabled)
        try lease.expire(now: now.addingTimeInterval(75))
        XCTAssertFalse(settings.disabled)
    }

    func testFailedRenewalRetainsHoldUntilOriginalExpiry() throws {
        let settings = FakeSettings()
        let journal = FakeJournal()
        let lease = SleepLease(settings: settings, journal: journal)
        try lease.renew(now: now)
        settings.failNextWrite = true
        XCTAssertThrowsError(try lease.renew(now: now.addingTimeInterval(10)))
        XCTAssertTrue(settings.disabled)
        XCTAssertEqual(journal.original, false)
        XCTAssertEqual(lease.expiresAt, now.addingTimeInterval(45))
        try lease.expire(now: now.addingTimeInterval(45))
        XCTAssertFalse(settings.disabled)
        XCTAssertNil(journal.original)
    }

    func testPreexistingOverrideIsPreserved() throws {
        let settings = FakeSettings(disabled: true)
        let journal = FakeJournal()
        let lease = SleepLease(settings: settings, journal: journal)
        try lease.renew(now: now)
        try lease.stop()
        XCTAssertTrue(settings.disabled)
        XCTAssertNil(journal.original)
    }

    func testHelperRestartRecoversPersistedOriginal() throws {
        let settings = FakeSettings(disabled: true)
        let journal = FakeJournal(original: false)
        let restarted = SleepLease(settings: settings, journal: journal)
        try restarted.recover()
        XCTAssertFalse(settings.disabled)
        XCTAssertNil(journal.original)
    }

    func testFailedJournalWriteDoesNotChangeSystemSetting() {
        let settings = FakeSettings()
        let journal = FakeJournal()
        journal.failSave = true
        let lease = SleepLease(settings: settings, journal: journal)
        XCTAssertThrowsError(try lease.renew(now: now))
        XCTAssertFalse(settings.disabled)
        XCTAssertEqual(settings.writes, 0)
    }

    func testFailedRestorationKeepsJournalForRetry() throws {
        let settings = FakeSettings()
        let journal = FakeJournal()
        let lease = SleepLease(settings: settings, journal: journal)
        try lease.renew(now: now)
        settings.failWrites = true
        XCTAssertThrowsError(try lease.stop())
        XCTAssertEqual(journal.original, false)
        settings.failWrites = false
        try lease.stop()
        XCTAssertFalse(settings.disabled)
        XCTAssertNil(journal.original)
    }

    func testFailedEnableRollsBackAndClearsJournal() {
        let settings = FakeSettings()
        settings.failNextWrite = true
        let journal = FakeJournal()
        let lease = SleepLease(settings: settings, journal: journal)
        XCTAssertThrowsError(try lease.renew(now: now))
        XCTAssertFalse(settings.disabled)
        XCTAssertNil(journal.original)
        XCTAssertNil(lease.expiresAt)
    }

    func testDurationHasNoDeadlineForIndefiniteSession() {
        XCTAssertNil(SessionDuration.indefinitely.deadline(from: now))
        XCTAssertEqual(SessionDuration.fifteenMinutes.deadline(from: now), now.addingTimeInterval(900))
        XCTAssertEqual(SessionDuration.twoHours.deadline(from: now), now.addingTimeInterval(7200))
    }

    func testCountdownsTickTogetherOnTheDeadline() {
        let deadline = now.addingTimeInterval(900)
        XCTAssertEqual(SessionDuration.countdown(to: deadline, at: now), "15:00")
        for offset in [0.0, 0.25, 0.999, 1, 59.5, 899.4] {
            let time = now.addingTimeInterval(offset)
            let tick = SessionDuration.lastTick(before: deadline, at: time)
            XCTAssertLessThanOrEqual(tick, time)
            XCTAssertGreaterThan(tick.addingTimeInterval(1), time)
            XCTAssertEqual(SessionDuration.countdown(to: deadline, at: tick), SessionDuration.countdown(to: deadline, at: time))
            XCTAssertNotEqual(SessionDuration.countdown(to: deadline, at: tick.addingTimeInterval(1)), SessionDuration.countdown(to: deadline, at: time))
        }
        XCTAssertEqual(SessionDuration.countdown(to: deadline, at: deadline.addingTimeInterval(5)), "0:00")
    }

    func testTypedTimes() {
        for (text, minutes) in [("45", 45), (" 90 ", 90), ("1h", 60), ("1h 30m", 90), ("1H30M", 90), ("1.5 hours", 90), ("1:30", 90), ("20 min", 20),
                                ("1시간 30분", 90), ("25분", 25), ("24h", 1440), ("1", 1)] {
            XCTAssertEqual(SessionDuration(text: text)?.rawValue, minutes * 60, text)
        }
        for text in ["", "0", "0h", "-5", "soon", "24h 1m", "1441", "1:75", "5s", "1h 30"] { XCTAssertNil(SessionDuration(text: text), text) }
        for minutes in [1, 15, 45, 60, 90, 125, 1440] {
            let duration = SessionDuration(minutes: minutes)!
            XCTAssertEqual(SessionDuration(text: duration.fieldText), duration, "\(duration.fieldText) can't be typed back in.")
        }
        XCTAssertNil(SessionDuration(rawValue: 61))
        XCTAssertEqual(SessionDuration(rawValue: -1), .automatic)
    }

    func testAutoAwakeNameAndCountdownEndActions() {
        XCTAssertEqual(SessionDuration.automatic.title, "Auto Awake")
        XCTAssertNil(SessionDuration.automatic.deadline(from: now))
        XCTAssertEqual(CountdownEndAction.allCases.map(\.title), ["Set to Auto", "Go to sleep"])
        // Saved choices must survive relaunches.
        XCTAssertEqual(CountdownEndAction(rawValue: "setToAuto"), .setToAuto)
        XCTAssertEqual(CountdownEndAction(rawValue: "sleep"), .sleep)
    }
}

private enum TestFailure: Error { case expected }

private final class FakeSettings: SleepSettings {
    var disabled: Bool
    var failWrites = false
    var failNextWrite = false
    var writes = 0
    init(disabled: Bool = false) { self.disabled = disabled }
    func isSleepDisabled() throws -> Bool { disabled }
    func setSleepDisabled(_ disabled: Bool) throws {
        writes += 1
        if failWrites || failNextWrite { failNextWrite = false; throw TestFailure.expected }
        self.disabled = disabled
    }
}

private final class FakeJournal: SleepJournal {
    var original: Bool?
    var failSave = false
    init(original: Bool? = nil) { self.original = original }
    func load() throws -> Bool? { original }
    func save(original: Bool) throws {
        if failSave { throw TestFailure.expected }
        self.original = original
    }
    func clear() throws { original = nil }
}
