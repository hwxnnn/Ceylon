import XCTest
@testable import CeylonCore

/// The countdown handoff itself lives in AwakeModel and is checked by Tools/VerifyReliability.swift.
final class SessionHandoffTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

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
