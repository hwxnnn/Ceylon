import XCTest
@testable import CeylonCore

/// The countdown handoff itself lives in AwakeModel and is checked by Tools/VerifyReliability.swift.
final class SessionHandoffTests: XCTestCase {
    private let start = ContinuousClock.now

    func testUnicodeTimerInput() {
        for (text, minutes) in [("４５", 45), ("٤٥", 45), ("１:30", 90), ("1:3０", 90),
                                ("１h 30m", 90), ("1시간 ３０분", 90), ("١.٥ hours", 90)] {
            XCTAssertEqual(SessionDuration(text: text), SessionDuration(minutes: minutes), text)
        }
        for text in ["１:６０", "²h 30m", "２５h", "1시간 Ⅲ분"] {
            XCTAssertNil(SessionDuration(text: text), text)
        }
    }

    func testWallClockJumpsOnlyChangeDisplayedDeadline() {
        for jump: TimeInterval in [-3600, 3600] {
            var session = KeepAwakeSession()
            session.setDuration(.tenMinutes, now: start)
            let changed = Date(timeIntervalSince1970: 1_000 + jump)
            XCTAssertEqual(session.displayedDeadline(at: start + .seconds(30), wallTime: changed), changed + 570)
            XCTAssertTrue(session.isAwake(at: start + .seconds(599)))
            XCTAssertFalse(session.isAwake(at: start + .seconds(600)))
            session.setDuration(.automatic, now: start)
            session.updateAutomatic(hasMatch: true, enabled: true, grace: .thirtySeconds, now: start)
            session.updateAutomatic(hasMatch: false, enabled: true, grace: .thirtySeconds, now: start)
            XCTAssertNil(session.displayedDeadline(at: start + .seconds(29), wallTime: changed))
            XCTAssertTrue(session.isAwake(at: start + .seconds(29)))
            XCTAssertFalse(session.isAwake(at: start + .seconds(30)))
        }
    }

    func testLongerGraceCannotReviveAnExpiredOrCancelledHold() {
        for priorDelay in [AutomationGracePeriod.immediately, .thirtySeconds] {
            var session = KeepAwakeSession()
            session.setDuration(.automatic, now: start)
            session.updateAutomatic(hasMatch: true, enabled: true, grace: priorDelay, now: start)
            session.updateAutomatic(hasMatch: false, enabled: true, grace: priorDelay, now: start + .seconds(1))
            XCTAssertFalse(session.isAwake(at: start + .seconds(62)))
            session.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: start + .seconds(62))
            XCTAssertNil(session.automaticDeadline)
            XCTAssertFalse(session.isAwake(at: start + .seconds(62)))
        }
    }

    func testLongerGraceCanExtendAStillActiveHold() {
        var session = KeepAwakeSession()
        session.setDuration(.automatic, now: start)
        session.updateAutomatic(hasMatch: true, enabled: true, grace: .thirtySeconds, now: start)
        session.updateAutomatic(hasMatch: false, enabled: true, grace: .thirtySeconds, now: start + .seconds(1))
        session.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: start + .seconds(12))
        XCTAssertEqual(session.automaticDeadline, start + .seconds(301))
        XCTAssertTrue(session.isAwake(at: start + .seconds(300)))
    }
}
