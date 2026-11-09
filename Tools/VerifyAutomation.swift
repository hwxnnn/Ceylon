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
        let suite = "com.ceylon.Ceylon.verify.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw failure("Couldn’t create isolated preferences.") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AwakeModel(defaults: defaults)
        defer {
            model.automation.isEnabled = false
            model.setAwake(false)
        }

        model.duration = .oneHour
        let restored = AwakeModel(defaults: defaults, monitorAutomatically: false)
        guard restored.duration == .oneHour, !restored.isManuallyAwake else {
            throw failure("The menu duration wasn’t restored independently of the manual session.")
        }
        model.duration = .thirtyMinutes
        let changed = AwakeModel(defaults: defaults, monitorAutomatically: false)
        guard changed.duration == .thirtyMinutes else {
            throw failure("The most recent menu duration wasn’t saved.")
        }

        guard let app = AutomaticActivityMonitor.runningApplications().first(where: { $0.bundleIdentifier == "com.openai.codex" }) else {
            throw failure("Open Codex before running the live app checks.")
        }
        var config = AutomationConfiguration()
        config.isEnabled = true
        config.agentsEnabled = false
        config.commandsEnabled = false
        config.gracePeriod = .immediately
        config.applications = [ApplicationRule(name: "Codex", bundleIdentifier: app.bundleIdentifier, path: app.path)]
        model.automation = config
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title).contains("Codex") }
        try checkPowerAssertion(expected: true)

        model.automation.appsEnabled = false
        guard !model.isAwake, model.automaticMatches.isEmpty else {
            throw failure("Disabling Apps didn’t release its match.")
        }
        try checkPowerAssertion(expected: false)
        model.automation.appsEnabled = true
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title).contains("Codex") }

        model.setAwake(true)
        model.automation.isEnabled = false
        guard model.isAwake && model.isManuallyAwake && !model.isAutomaticallyAwake else {
            throw failure("Disabling automation interrupted the manual session.")
        }
        model.setAwake(false)
        guard !model.isAwake else { throw failure("The manual session didn’t release its assertion.") }
        try checkPowerAssertion(expected: false)

        config.applications = []
        config.appsEnabled = false
        config.agentsEnabled = true
        model.automation = config
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title).contains(CodingAgent.codexDesktop.title) }
        model.automation.agentsEnabled = false
        guard !model.isAwake, model.automaticMatches.isEmpty else {
            throw failure("Disabling Agents didn’t release its match.")
        }
        try checkPowerAssertion(expected: false)
        model.automation.isEnabled = false

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("wget")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }

        config.commands = [CommandRule(command: "wget")]
        config.agentsEnabled = false
        config.commandsEnabled = true
        model.automation = config
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title).contains("wget") }
        try checkPowerAssertion(expected: true)
        model.automation.commandsEnabled = false
        guard !model.isAwake, model.automaticMatches.isEmpty else {
            throw failure("Disabling Commands didn’t release its match.")
        }
        try checkPowerAssertion(expected: false)
        model.automation.commandsEnabled = true
        try waitUntil { model.isAwake && model.automaticMatches.map(\.title).contains("wget") }
        child.terminate()
        child.waitUntilExit()
        try waitUntil { !model.automaticMatches.map(\.title).contains("wget") }
        guard model.isAwake == !model.automaticMatches.isEmpty else {
            throw failure("Ending the command didn’t preserve the remaining automatic conditions.")
        }
        try checkPowerAssertion(expected: model.isAwake)
        model.automation.isEnabled = false
        guard !model.isAwake else { throw failure("Disabling automatic mode didn’t allow sleep.") }
        try checkPowerAssertion(expected: false)

        // All groups off must cancel an outstanding automatic grace period.
        config.agentsEnabled = true
        config.commandsEnabled = false
        config.gracePeriod = .fiveMinutes
        model.automation = config
        try waitUntil { model.isAwake && !model.automaticMatches.isEmpty }
        model.automation.agentsEnabled = false
        guard !model.isAwake, model.automationStatus == "No conditions enabled" else {
            throw failure("Turning off every group didn’t cancel the automatic grace period.")
        }
        try checkPowerAssertion(expected: false)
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
