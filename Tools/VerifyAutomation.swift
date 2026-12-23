// Uses isolated preferences and short-lived local fixtures; no agent requests are made.
import AppKit
import IOKit.pwr_mgt

@main
struct VerifyAutomation {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try verify(); print("Automatic keep-awake integration checks passed.") }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    @MainActor private static func verify() throws {
        let suite = FileManager.default.temporaryDirectory.path + "/com.ceylon.Ceylon.verify.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw failure("Couldn’t create isolated preferences.") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AwakeModel(defaults: defaults)
        defer { model.setAwake(false) }

        guard let app = AutomaticActivityMonitor.runningApplications().first(where: { $0.bundleIdentifier == "com.openai.codex" }) else {
            throw failure("Open Codex before running the live app check.")
        }
        let appRule = ApplicationRule(name: "Codex", bundleIdentifier: app.bundleIdentifier, path: app.path)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("ceylon-auto-fixture")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["30"]
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }

        var config = AutomationConfiguration()
        config.agentsEnabled = false
        config.gracePeriod = .immediately
        config.applications = [appRule]
        config.commands = [CommandRule(command: binary.path)]
        model.automation = config
        model.duration = .automatic
        try require(!model.hasActiveSession && !model.isAwake, "Saving Auto unexpectedly armed it.")
        model.setAwake(true)
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title) == ["Codex"] }
        try checkPowerAssertion(expected: true)

        model.automation.appsEnabled = false
        try require(model.isAutoSession && !model.isAwake, "Auto did not allow sleep between matches.")
        try checkPowerAssertion(expected: false)
        try child.run()
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title) == [binary.path] }
        try checkPowerAssertion(expected: true)

        model.automation.appsEnabled = true
        try waitUntil { model.automaticMatches.count == 2 }
        child.terminate()
        child.waitUntilExit()
        try waitUntil { model.automaticMatches.map(\.title) == ["Codex"] }
        try require(model.isAwake, "Auto released the assertion while an app still matched.")

        model.automation.gracePeriod = .fiveMinutes
        model.automation.applications = []
        try require(model.isAwake && model.automaticMatches.isEmpty, "Auto skipped the configured release delay.")
        model.automation.appsEnabled = false
        model.automation.commandsEnabled = false
        try require(model.isAutoSession && !model.isAwake && model.automationStatus == "No conditions enabled",
                    "Disabling all rule groups did not cancel the release delay.")
        try checkPowerAssertion(expected: false)

        model.automation.applications = [appRule]
        model.automation.appsEnabled = true
        try waitUntil { model.isAwake && !model.automaticMatches.isEmpty }
        model.duration = .thirtyMinutes
        try require(model.isManuallyAwake && model.isAwake && model.deadline != nil && model.automaticMatches.isEmpty,
                    "Changing from Auto to a timer did not replace the active mode.")
        try checkPowerAssertion(expected: true)
        model.duration = .automatic
        try waitUntil { model.isAutoSession && model.isAwake && model.deadline == nil }
        model.setAwake(false)
        model.applyAutomaticScan(matches: [AutomationMatch(id: "app:\(appRule.id)", title: appRule.name)], error: nil)
        try require(!model.hasActiveSession && !model.isAwake && model.automaticMatches.isEmpty,
                    "A later match reactivated Auto after End.")
        try checkPowerAssertion(expected: false)

        let restored = AwakeModel(defaults: defaults, monitorAutomatically: false)
        try require(restored.duration == .automatic && !restored.hasActiveSession,
                    "Relaunch did not restore the Auto choice independently of session state.")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func checkPowerAssertion(expected: Bool) throws {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let entries = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            throw failure("Couldn’t read live power assertions.")
        }
        let ownsAssertion = (entries[NSNumber(value: getpid())] ?? []).contains {
            $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleSystemSleep
        }
        guard ownsAssertion == expected else { throw failure("Live power assertion didn’t match the automatic session.") }
    }

    @MainActor private static func waitUntil(_ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition() {
            guard Date() < deadline else { throw failure("Timed out waiting for the automatic session to update.") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private static func failure(_ message: String) -> Error {
        NSError(domain: "Ceylon.Integration", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
