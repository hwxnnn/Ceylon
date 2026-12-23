// Simulates thermal notifications with isolated preferences; never heats the Mac.
import AppKit
import IOKit.pwr_mgt

@main
struct VerifyHeatProtection {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try verify(); print("Heat Protection integration checks passed.") }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    @MainActor private static func verify() throws {
        let suite = FileManager.default.temporaryDirectory.path + "/com.ceylon.HeatProtection.verify.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var state = ProcessInfo.ThermalState.nominal
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false, thermalStateProvider: { state })
        defer { model.setAwake(false) }
        try require(!model.heatProtectionEnabled, "Protection should be opt-in.")
        model.keepDisplayOn = true
        model.duration = .fifteenMinutes
        model.setAwake(true)
        let deadline = model.deadline
        model.heatProtectionEnabled = true

        for next in [ProcessInfo.ThermalState.fair, .serious, .critical, .fair, .nominal] {
            state = next
            NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
            try waitUntil { model.thermalState == next }
            let paused = next == .serious || next == .critical
            try require(model.isAwake == !paused && model.isHeatProtectionActive == paused,
                        "Unexpected power state at thermal level \(next.rawValue).")
            try require(model.isManuallyAwake && model.deadline == deadline, "Thermal transitions changed the manual deadline.")
            try checkAssertions(awake: !paused, display: !paused)
        }

        state = .serious
        // Starting a new session must check the current state even before a notification arrives.
        model.setAwake(true)
        try require(!model.isAwake && model.isManuallyAwake, "A new manual request bypassed protection.")
        model.heatProtectionEnabled = false
        try require(model.isAwake, "Disabling protection didn't resume a hot session.")
        try checkAssertions(awake: true, display: true)
        model.heatProtectionEnabled = true
        try checkAssertions(awake: false, display: false)
        let restored = AwakeModel(defaults: defaults, monitorAutomatically: false, thermalStateProvider: { state })
        try require(restored.heatProtectionEnabled && restored.isHeatProtectionActive, "Saved protection wasn't applied on hot launch.")
        restored.setAwake(true)
        try require(!restored.isAwake, "A hot launch bypassed protection.")
        restored.setAwake(false)

        model.setAwake(false)
        state = .nominal
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        try waitUntil { model.thermalState == .nominal }
        try require(!model.isAwake, "Cooling restarted a cancelled manual session.")

        // Real command detection and real IOKit assertions exercise automatic ownership too.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("ceylon-thermal-fixture")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["60"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let automatic = AwakeModel(defaults: defaults, thermalStateProvider: { state })
        defer { automatic.setAwake(false) }
        automatic.keepDisplayOn = true
        automatic.automation.appsEnabled = false
        automatic.automation.agentsEnabled = false
        automatic.automation.commands = [CommandRule(command: binary.path)]
        automatic.automation.gracePeriod = .immediately
        automatic.duration = .automatic
        automatic.setAwake(true)
        try waitUntil { automatic.isAwake && automatic.isAutoSession }
        try checkAssertions(awake: true, display: true)
        state = .critical
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        try waitUntil { !automatic.isAwake }
        try require(automatic.isAutoSession && !automatic.automaticMatches.isEmpty, "Pausing cleared the Auto session or its match.")
        try require(automatic.automationStatus == "Paused by Heat Protection", "Automatic status didn't explain the pause.")
        try checkAssertions(awake: false, display: false)
        state = .fair
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        try waitUntil { automatic.isAwake }
        try checkAssertions(awake: true, display: true)
        state = .serious
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        try waitUntil { !automatic.isAwake }
        child.terminate()
        child.waitUntilExit()
        try waitUntil { automatic.automaticMatches.isEmpty }
        state = .nominal
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        try waitUntil { automatic.thermalState == .nominal }
        try require(automatic.isAutoSession && !automatic.isAwake, "Cooling held the Mac awake without an Auto match.")
        try checkAssertions(awake: false, display: false)
    }

    private static func checkAssertions(awake: Bool, display: Bool) throws {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let entries = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            throw failure("Couldn't read live power assertions.")
        }
        let types = Set((entries[NSNumber(value: getpid())] ?? []).compactMap { $0[kIOPMAssertionTypeKey] as? String })
        try require(types.contains(kIOPMAssertionTypePreventUserIdleSystemSleep) == awake, "System assertion didn't match protection.")
        try require(types.contains(kIOPMAssertionTypePreventUserIdleDisplaySleep) == display, "Display assertion didn't match protection.")
        if !awake { try require(!types.contains("UserIsActive"), "User activity survived protection.") }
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
        NSError(domain: "Ceylon.HeatProtection", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
