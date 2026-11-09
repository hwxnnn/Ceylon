import Foundation
import IOKit.pwr_mgt

final class PowerAssertions {
    private var system: IOPMAssertionID = 0
    private var display: IOPMAssertionID = 0
    private var userActivity: IOPMAssertionID = 0

    func start(keepDisplayOn: Bool, keepUserActive: Bool = false) throws {
        if system == 0 {
            system = try make(type: kIOPMAssertionTypePreventUserIdleSystemSleep,
                              reason: "Ceylon is keeping this Mac awake")
        }
        try updateDisplay(keepOn: keepDisplayOn)
        try updateUserActivity(keepActive: keepUserActive)
    }

    func updateDisplay(keepOn: Bool) throws {
        if keepOn, display == 0 {
            display = try make(type: kIOPMAssertionTypePreventUserIdleDisplaySleep,
                               reason: "Ceylon is keeping the display on")
        } else if !keepOn, display != 0 {
            IOPMAssertionRelease(display)
            display = 0
        }
    }

    func updateUserActivity(keepActive: Bool) throws {
        if keepActive {
            // Renewed by the session tick while the closed lid is dimmed. Display-sleep
            // prevention alone does not cover an independent idle screen-saver timer.
            let result = IOPMAssertionDeclareUserActivity("Ceylon is keeping the closed-lid session active" as CFString,
                                                        kIOPMUserActiveLocal, &userActivity)
            guard result == kIOReturnSuccess else {
                throw NSError(domain: "Ceylon.Power", code: Int(result), userInfo: [
                    NSLocalizedDescriptionKey: "macOS couldn’t keep the closed-lid session active. Try again."
                ])
            }
        } else if userActivity != 0 {
            IOPMAssertionRelease(userActivity)
            userActivity = 0
        }
    }

    func stop() {
        if userActivity != 0 { IOPMAssertionRelease(userActivity); userActivity = 0 }
        if display != 0 { IOPMAssertionRelease(display); display = 0 }
        if system != 0 { IOPMAssertionRelease(system); system = 0 }
    }

    private func make(type: String, reason: String) throws -> IOPMAssertionID {
        var assertion: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(type as CFString,
                                               IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               reason as CFString, &assertion)
        guard result == kIOReturnSuccess else {
            throw NSError(domain: "Ceylon.Power", code: Int(result), userInfo: [
                NSLocalizedDescriptionKey: "macOS couldn’t start the keep-awake session. Try again."
            ])
        }
        return assertion
    }

    deinit { stop() }
}
