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

    func testPmsetOutputWithoutSleepDisabledMeansSleepIsAllowed() {
        let title = "System-wide power settings:\n"
        let inUse = "Currently in use:\n standby              1\n sleep                1 (sleep prevented by SleepDisabler)\n"
        for (output, expected) in [
            (title + " SleepDisabled\t\t0\n" + inUse, false),
            (title + " SleepDisabled\t\t1\n" + inUse, true),
            (title + " SleepDisabled\t\t1\n DestroyFVKeyOnStandby\t\t0\n" + inUse, true),
            // pmset leaves out the settings in use if it can't read them, but the value still counts.
            (title + " SleepDisabled\t\t1\n", true),
            (title + inUse, false),
            (title + " DestroyFVKeyOnStandby\t\t1\n" + inUse, false),
            (inUse, false)
        ] { XCTAssertEqual(PmsetOutput.isSleepDisabled(in: output), expected, output) }

        // Anything else is unknown, and mustn't pass for the default.
        for output in ["", "\n", title, "Currently in use:\n", "Currently in use:\n sleep unknown\n",
                       title + " SleepDisabled 0\n SleepDisabled 0\n" + inUse, title + " DestroyFVKeyOnStandby\t\t1\n", "Usage: pmset <options>\n",
                       title + " SleepDisabled\n" + inUse, title + " SleepDisabled\t\t2\n" + inUse,
                       title + " SleepDisabled\t\t0 1\n" + inUse, title + " SleepDisabled: 1\n" + inUse,
                       title + " SleepDisabled\t\t0\n SleepDisabled\t\t1\n" + inUse] {
            XCTAssertNil(PmsetOutput.isSleepDisabled(in: output), output)
        }
    }

    func testSessionStartsAndRestoresWhenMacOSHasNoSleepSetting() throws {
        let pmset = FakePmset()
        let journal = FakeJournal()
        let lease = SleepLease(settings: pmset, journal: journal)
        try lease.renew(now: now)
        XCTAssertEqual(pmset.sleepDisabled, true)
        XCTAssertEqual(journal.original, false)
        try lease.expire(now: now.addingTimeInterval(45))
        XCTAssertEqual(pmset.sleepDisabled, false)
        XCTAssertNil(journal.original)
        XCTAssertNil(lease.expiresAt)
        // macOS lists the setting from now on.
        try lease.renew(now: now.addingTimeInterval(60))
        XCTAssertEqual(journal.original, false)
        try lease.stop()
        XCTAssertEqual(pmset.writes, [true, false, true, false])
        XCTAssertNil(journal.original)
    }

    func testListedOverrideIsPreserved() throws {
        let pmset = FakePmset(sleepDisabled: true)
        let journal = FakeJournal()
        let lease = SleepLease(settings: pmset, journal: journal)
        try lease.renew(now: now)
        XCTAssertEqual(journal.original, true)
        try lease.stop()
        XCTAssertEqual(pmset.sleepDisabled, true)
        XCTAssertNil(journal.original)
    }

    func testUnknownSettingIsNeitherSavedNorChanged() {
        for output in ["", "System-wide power settings:\n", " SleepDisabled\t\t2\nCurrently in use:\n sleep                1\n"] {
            let pmset = FakePmset(sleepDisabled: true)
            pmset.output = output
            let journal = FakeJournal()
            let lease = SleepLease(settings: pmset, journal: journal)
            XCTAssertThrowsError(try lease.renew(now: now), output)
            XCTAssertEqual(pmset.writes, [], output)
            XCTAssertNil(journal.original, output)
            XCTAssertNil(lease.expiresAt, output)
        }
    }

    func testOverrideThatMacOSDoesNotListIsNotActive() {
        let pmset = FakePmset()
        pmset.ignoresWrites = true
        let journal = FakeJournal()
        let lease = SleepLease(settings: pmset, journal: journal)
        XCTAssertThrowsError(try lease.renew(now: now))
        XCTAssertEqual(pmset.writes, [true, false])
        XCTAssertNil(journal.original)
        XCTAssertNil(lease.expiresAt)
    }

    func testUnconfirmedRestorationKeepsJournalForRetry() throws {
        let pmset = FakePmset()
        let journal = FakeJournal()
        let lease = SleepLease(settings: pmset, journal: journal)
        try lease.renew(now: now)
        pmset.output = ""
        XCTAssertThrowsError(try lease.stop())
        XCTAssertEqual(journal.original, false)
        XCTAssertTrue(lease.hasPendingRestore)
        pmset.output = nil
        try lease.recover()
        XCTAssertEqual(pmset.sleepDisabled, false)
        XCTAssertFalse(lease.hasPendingRestore)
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

    func testAutoModeNameAndCountdownEndActions() {
        XCTAssertEqual(SessionDuration.automatic.title, "Auto Mode")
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

/// Lists settings as pmset does, leaving SleepDisabled out until something sets it.
private final class FakePmset: SleepSettings {
    var sleepDisabled: Bool?
    var output: String?
    var ignoresWrites = false
    var writes: [Bool] = []
    init(sleepDisabled: Bool? = nil) { self.sleepDisabled = sleepDisabled }
    func isSleepDisabled() throws -> Bool {
        let setting = sleepDisabled.map { " SleepDisabled\t\t\($0 ? 1 : 0)\n" } ?? ""
        let listing = "System-wide power settings:\n\(setting)Currently in use:\n sleep                1\n"
        guard let disabled = PmsetOutput.isSleepDisabled(in: output ?? listing) else { throw TestFailure.expected }
        return disabled
    }
    func setSleepDisabled(_ disabled: Bool) throws {
        writes.append(disabled)
        if !ignoresWrites { sleepDisabled = disabled }
        guard try isSleepDisabled() == disabled else { throw TestFailure.expected }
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
