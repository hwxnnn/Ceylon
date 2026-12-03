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
