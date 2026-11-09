import Foundation
import IOKit.pwr_mgt

@main
struct VerifyPowerAssertions {
    static func main() {
        do { try verify() }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    private static func verify() throws {
        let power = PowerAssertions()
        defer { power.stop() }

        try power.start(keepDisplayOn: false)
        try require(ownedTypes() == [kIOPMAssertionTypePreventUserIdleSystemSleep],
                    "The session must prevent idle system sleep while allowing display sleep.")

        try power.updateDisplay(keepOn: true)
        try require(ownedTypes() == [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep],
                    "Enabling the display option must acquire both assertions.")

        try power.updateDisplay(keepOn: false)
        try require(ownedTypes() == [kIOPMAssertionTypePreventUserIdleSystemSleep],
                    "Turning the display option off must preserve the system assertion.")

        let closed = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: true,
                                            isLidClosed: true, keepDisplayOn: false)
        try power.updateDisplay(keepOn: closed.keepDisplayOn)
        try require(ownedTypes() == [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep],
                    "Closed-lid mode must prevent display sleep even when Keep display on is off.")
        try power.updateUserActivity(keepActive: closed.shouldDim)
        try require(ownedTypes().contains("UserIsActive"),
                    "Closed-lid mode must declare activity to postpone the idle screen saver.")
        try power.updateUserActivity(keepActive: closed.shouldDim)
        try require(ownedCount(type: "UserIsActive") == 1,
                    "Renewing closed-lid activity must reuse the assertion instead of leaking it.")

        let opened = ClosedLidDisplayPolicy(isAwake: true, closedLidEnabled: true,
                                            isLidClosed: false, keepDisplayOn: false)
        try power.updateDisplay(keepOn: opened.keepDisplayOn)
        try power.updateUserActivity(keepActive: opened.shouldDim)
        try require(ownedTypes() == [kIOPMAssertionTypePreventUserIdleSystemSleep],
                    "Opening the lid must restore the display sleep preference.")

        power.stop()
        try require(ownedTypes().isEmpty, "Stopping must release every assertion owned by this process.")
        print("Power assertion integration checks passed.")
    }

    private static func ownedTypes() -> Set<String> {
        Set(ownedAssertions().compactMap { $0[kIOPMAssertionTypeKey] as? String })
    }

    private static func ownedCount(type: String) -> Int {
        ownedAssertions().filter { $0[kIOPMAssertionTypeKey] as? String == type }.count
    }

    private static func ownedAssertions() -> [[String: Any]] {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let entries = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return entries[NSNumber(value: getpid())] ?? []
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else {
            throw NSError(domain: "Ceylon.Integration", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
