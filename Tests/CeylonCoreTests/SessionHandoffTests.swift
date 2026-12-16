import XCTest
@testable import CeylonCore

final class SessionHandoffTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    func testExpiredCountdownKeepsHoldUntilFirstMatchingScan() {
        var session = KeepAwakeSession()
        session.setDuration(.fifteenMinutes, now: start)
        let expiry = start.addingTimeInterval(900)
        XCTAssertFalse(session.finishCountdown(action: .setToAuto, now: expiry - 1, waitForScan: true))
        XCTAssertTrue(session.finishCountdown(action: .setToAuto, now: expiry, waitForScan: true))
        session.updateAutomatic(hasMatch: false, enabled: true, grace: .immediately,
                                now: expiry, completedScan: false)
        XCTAssertNil(session.manualDeadline)
        XCTAssertTrue(session.isAwake(at: expiry + 0.1))
        session.updateAutomatic(hasMatch: true, enabled: true, grace: .immediately, now: expiry + 0.1)
        XCTAssertNil(session.automaticHandoffDeadline)
        XCTAssertTrue(session.isAwake(at: expiry + 8))
    }

    func testHandoffWithNoMatchEndsWithoutStartingGrace() {
        var session = KeepAwakeSession()
        session.setDuration(.fifteenMinutes, now: start)
        let expiry = start.addingTimeInterval(900)
        XCTAssertTrue(session.finishCountdown(action: .setToAuto, now: expiry, waitForScan: true))
        session.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: expiry + 0.5)
        XCTAssertNil(session.automaticHandoffDeadline)
        XCTAssertNil(session.automaticDeadline)
        XCTAssertFalse(session.isAwake(at: expiry + 0.5))
    }

    func testHandoffHasABoundedWaitAndCanBeDisabled() {
        let expiry = start.addingTimeInterval(900)
        for enabled in [true, false] {
            var session = KeepAwakeSession()
            session.setDuration(.fifteenMinutes, now: start)
            XCTAssertTrue(session.finishCountdown(action: .setToAuto, now: expiry, waitForScan: true))
            session.updateAutomatic(hasMatch: false, enabled: enabled, grace: .thirtySeconds,
                                    now: expiry + 1, completedScan: false)
            XCTAssertEqual(session.isAwake(at: expiry + 1), enabled)
            XCTAssertFalse(session.isAwake(at: expiry + 5))
            session.expireAutomaticTimers(at: expiry + 5)
            XCTAssertNil(session.automaticHandoffDeadline)
        }
    }

    func testSleepingAndPausedCountdownsDoNotCreateHandoffHold() {
        let expiry = start.addingTimeInterval(900)
        for action in CountdownEndAction.allCases {
            var session = KeepAwakeSession()
            session.setDuration(.fifteenMinutes, now: start)
            XCTAssertTrue(session.finishCountdown(action: action, now: expiry, waitForScan: action == .sleep))
            XCTAssertNil(session.automaticHandoffDeadline)
            XCTAssertEqual(session.isAutomatic, action == .setToAuto)
            XCTAssertFalse(session.isAwake(at: expiry))
        }
    }

    func testLongerGraceCannotReviveAnExpiredOrCancelledHold() {
        for priorDelay in [AutomationGracePeriod.immediately, .thirtySeconds] {
            var session = KeepAwakeSession()
            session.setDuration(.automatic, now: start)
            session.updateAutomatic(hasMatch: true, enabled: true, grace: priorDelay, now: start)
            session.updateAutomatic(hasMatch: false, enabled: true, grace: priorDelay, now: start + 1)
            XCTAssertFalse(session.isAwake(at: start + 62))
            session.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: start + 62)
            XCTAssertNil(session.automaticDeadline)
            XCTAssertFalse(session.isAwake(at: start + 62))
        }
    }

    func testLongerGraceCanExtendAStillActiveHold() {
        var session = KeepAwakeSession()
        session.setDuration(.automatic, now: start)
        session.updateAutomatic(hasMatch: true, enabled: true, grace: .thirtySeconds, now: start)
        session.updateAutomatic(hasMatch: false, enabled: true, grace: .thirtySeconds, now: start + 1)
        session.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: start + 12)
        XCTAssertEqual(session.automaticDeadline, start + 301)
        XCTAssertTrue(session.isAwake(at: start + 300))
    }
}
