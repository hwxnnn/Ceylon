// Isolated preferences and simulated power/sleep events; never drains or sleeps the Mac.
import AppKit
import IOKit.pwr_mgt
import SwiftUI

@main
struct VerifyAdvancedSettings {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try verify(); print("Advanced settings integration checks passed.") }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    @MainActor private static func verify() throws {
        let suite = FileManager.default.temporaryDirectory.path + "/com.ceylon.AdvancedSettings.verify.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var power = PowerSourceState(source: .powerAdapter, batteryPercentage: 80)
        var thermal = ProcessInfo.ThermalState.nominal
        let model = AwakeModel(defaults: defaults, thermalStateProvider: { thermal }, powerSourceProvider: { power })
        defer { model.setAwake(false) }
        try require(!model.lowBatteryProtectionEnabled && !model.powerAdapterOnly &&
                    !model.endSessionOnSleep && !model.showMenuBarCountdown && model.lowBatteryThreshold == .twentyPercent,
                    "New preferences must be opt-in, with a 20% battery limit.")
        let live = PowerSourceMonitor.currentState()
        if let percentage = live.batteryPercentage {
            try require((0...100).contains(percentage), "Native battery reading was invalid.")
        }

        model.duration = .oneHour
        model.keepDisplayOn = true
        model.setAwake(true)
        let deadline = model.deadline
        let label = NSHostingView(rootView: MenuBarLabel(model: model))
        let iconWidth = label.fittingSize.width
        model.showMenuBarCountdown = true
        try waitUntil { label.fittingSize.width > iconWidth + 20 }
        model.lowBatteryProtectionEnabled = true

        for (percentage, paused) in [(21, false), (20, true), (0, true), (21, false)] {
            power = PowerSourceState(source: .battery, batteryPercentage: percentage)
            refreshPower()
            try require(model.isAwake == !paused && model.pauseReason == (paused ? .lowBattery : nil),
                        "Unexpected low-battery behavior at \(percentage)%.")
            try require(model.isManuallyAwake && model.deadline == deadline, "A battery transition changed the timer.")
            try checkAssertions(awake: !paused, display: !paused)
            try waitUntil { paused ? abs(label.fittingSize.width - iconWidth) < 1 : label.fittingSize.width > iconWidth + 20 }
        }

        power = PowerSourceState(source: .battery, batteryPercentage: 25)
        model.lowBatteryThreshold = .thirtyPercent
        try require(!model.isAwake && model.pauseReason == .lowBattery, "Changing the battery limit didn't take effect immediately.")
        power = PowerSourceState(source: .powerAdapter, batteryPercentage: 5)
        refreshPower()
        try require(model.isAwake, "Charging at a low percentage didn't resume the session.")
        model.powerAdapterOnly = true
        power = PowerSourceState(source: .battery, batteryPercentage: 90)
        refreshPower()
        try require(!model.isAwake && model.pauseReason == .powerAdapterRequired, "Adapter-only operation allowed battery use.")
        try checkAssertions(awake: false, display: false)
        power = PowerSourceState(source: .battery, batteryPercentage: 20)
        refreshPower()
        try require(!model.isAwake && model.pauseReason == .lowBattery, "Adapter-only operation hid the low battery.")
        power = PowerSourceState(source: .battery, batteryPercentage: 90)
        refreshPower()
        model.heatProtectionEnabled = true
        thermal = .serious
        refreshPower()
        try require(model.pauseReason == .heatProtection, "Heat Protection should take precedence over the battery pause.")
        thermal = .nominal
        refreshPower()
        try require(!model.isAwake && model.pauseReason == .powerAdapterRequired, "Cooling bypassed the adapter requirement.")
        model.powerAdapterOnly = false
        try require(model.isAwake && model.deadline == deadline, "Disabling adapter-only operation didn't resume the original timer.")

        postSleep()
        try require(model.isManuallyAwake && model.deadline == deadline, "Sleep ended a session without opting in.")
        model.endSessionOnSleep = true
        postSleep()
        refreshPower()
        try require(!model.isAwake && !model.isManuallyAwake && model.deadline == nil, "An ended session resumed after waking.")
        try checkAssertions(awake: false, display: false)
        try waitUntil { abs(label.fittingSize.width - iconWidth) < 1 }
        model.duration = .indefinitely
        model.setAwake(true)
        try waitUntil { abs(label.fittingSize.width - iconWidth) < 1 }
        model.setAwake(false)

        let restored = AwakeModel(defaults: defaults, monitorAutomatically: false,
                                  thermalStateProvider: { .nominal }, powerSourceProvider: { power })
        try require(restored.lowBatteryProtectionEnabled && restored.lowBatteryThreshold == .thirtyPercent &&
                    !restored.powerAdapterOnly && restored.endSessionOnSleep && restored.showMenuBarCountdown,
                    "Advanced preferences weren't restored.")
        try require(!restored.isManuallyAwake, "Relaunch restored a manual session.")
        defaults.set(99, forKey: "lowBatteryThreshold")
        let invalid = AwakeModel(defaults: defaults, monitorAutomatically: false, powerSourceProvider: { power })
        try require(invalid.lowBatteryThreshold == .twentyPercent, "An invalid saved battery limit didn't use the default.")

        // Exercise automatic ownership with a real local process and real IOKit assertions.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("ceylon-advanced-fixture")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["60"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        power = PowerSourceState(source: .powerAdapter, batteryPercentage: 80)
        model.automation.appsEnabled = false
        model.automation.agentsEnabled = false
        model.automation.commands = [CommandRule(command: binary.path)]
        model.automation.gracePeriod = .immediately
        model.duration = .automatic
        model.setAwake(true)
        try waitUntil { model.isAutoSession && model.isAwake }
        postSleep()
        try require(model.isAutoSession && model.isAwake, "The manual sleep setting ended Auto.")
        try waitUntil { abs(label.fittingSize.width - iconWidth) < 1 }
        power = PowerSourceState(source: .battery, batteryPercentage: 10)
        refreshPower()
        try require(model.isAutoSession && !model.isAwake && model.automationStatus == "Paused for low battery",
                    "Battery protection didn't pause automatic keep-awake.")
        try checkAssertions(awake: false, display: false)
        power = PowerSourceState(source: .powerAdapter, batteryPercentage: 10)
        refreshPower()
        try require(model.isAwake, "Connecting power didn't resume an active automatic match.")
        power = PowerSourceState(source: .battery, batteryPercentage: 10)
        refreshPower()
        child.terminate()
        child.waitUntilExit()
        try waitUntil { model.automaticMatches.isEmpty }
        power = PowerSourceState(source: .powerAdapter, batteryPercentage: 80)
        refreshPower()
        try require(model.isAutoSession && !model.isAwake, "Connecting power held the Mac awake without an Auto match.")
        try checkAssertions(awake: false, display: false)
    }

    private static func postSleep() {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
    }

    private static func refreshPower() {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
    }

    private static func checkAssertions(awake: Bool, display: Bool) throws {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let entries = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            throw failure("Couldn't read live power assertions.")
        }
        let types = Set((entries[NSNumber(value: getpid())] ?? []).compactMap { $0[kIOPMAssertionTypeKey] as? String })
        try require(types.contains(kIOPMAssertionTypePreventUserIdleSystemSleep) == awake, "System assertion didn't match the power policy.")
        try require(types.contains(kIOPMAssertionTypePreventUserIdleDisplaySleep) == display, "Display assertion didn't match the power policy.")
        if !awake { try require(!types.contains("UserIsActive"), "A paused session retained user activity.") }
    }

    @MainActor private static func waitUntil(_ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition() {
            guard Date() < deadline else { throw failure("Timed out waiting for a state change.") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func failure(_ message: String) -> Error {
        NSError(domain: "Ceylon.AdvancedSettings", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
