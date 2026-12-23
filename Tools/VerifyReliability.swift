// Run via Tools/verify-reliability.sh. --simulated skips checks that hold live IOKit assertions.
import AppKit
import Combine
import IOKit.pwr_mgt
import ServiceManagement

@MainActor
private final class TestHelper: ClosedLidHelper {
    let status = SMAppService.Status.enabled
    var onConnectionLoss: (() -> Void)?
    var failRenewal = false
    var renewalDelay: Duration?
    var releasedLease = true
    var attempts = 0
    var ends = 0
    var disconnects = 0

    func register() throws {}
    func unregister() async throws {}
    func renew() async throws {
        attempts += 1
        if let renewalDelay { try await Task.sleep(for: renewalDelay) }
        if failRenewal { throw failure("Simulated helper timeout") }
    }
    func end() async throws -> Bool { ends += 1; return releasedLease }
    func disconnect() { disconnects += 1 }
}

private final class TestMac: DisplayBrightness, LidStateProviding, PowerAsserting {
    var power = PowerSourceState.Source.powerAdapter
    var onlineDisplays: OnlineDisplays = .builtInOnly
    var offline = false
    var backlight: Float = 0.5
    func brightness() throws -> Float { backlight }
    func setBrightness(_ value: Float) throws {
        if offline { throw failure("Simulated offline panel") }
        backlight = value
    }
    var isClosed = false
    var closingCausesSleep = true
    var display = false
    var activity = false
    var stops = 0
    var sleeps = 0
    func preventIdleSystemSleep() {}
    func updateDisplay(keepOn: Bool) { display = keepOn }
    func updateUserActivity(keepActive: Bool) { activity = keepActive }
    func stop() { stops += 1; display = false; activity = false }
    func sleepSystem() { sleeps += 1 }
}

private func failure(_ message: String) -> NSError {
    NSError(domain: "Ceylon.VerifyReliability", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

@main
@MainActor
struct VerifyReliability {
    static func main() async {
        do { try await verify() }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    private static func verify() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        if !CommandLine.arguments.contains("--simulated") {
            try await verifyLease()
            try await verifyScans()
        }
        try verifyCommandTimeout()
        try await verifyHandoff()
        try await verifyHandoffLimits()
        try await verifyUpdates()
        try await verifyRestart()
        try await verifyTimerChoices()
        try await verifyLidWarning()
        try await verifyAgents()
        try await verifyPlugin()
        try await verifyLanguage()
        try await verifyDock()
        try await verifyCleanup()
        try await verifyStalledScan()
        try await verifyCustomAgents()
        print("Keep-awake reliability checks passed.")
    }

    private static func verifyLease() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Reliability.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "closedLidEnabled")
        defaults.set(0.5, forKey: ClosedLidDisplay.defaultsKey)
        let helper = TestHelper()
        helper.failRenewal = true
        let panel = TestMac()
        panel.offline = true
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false, helper: helper, display: panel,
                               lid: panel)
        model.setAwake(true)
        try require(model.waitingForLidProtection, "The menu claimed lid protection before the helper replied.")
        try require(ownsSystemAssertion() && model.isAwake, "A backlight failure dropped idle-sleep protection.")
        try await waitUntil { helper.attempts > 0 && model.errorMessage == "Simulated helper timeout" }
        try require(model.closedLidEnabled && defaults.bool(forKey: "closedLidEnabled") && helper.disconnects == 0,
                    "A timeout disabled lid protection or abandoned a possible lease.")
        try require(model.waitingForLidProtection && ownsSystemAssertion(), "A failed renewal incorrectly changed protection.")
        helper.failRenewal = false
        // Exercise the real periodic renewal without forcing a wake or changing the session.
        try await waitUntil { !model.waitingForLidProtection }
        try require(helper.attempts >= 2 && helper.ends == 0, "Periodic recovery released the lease.")
        helper.onConnectionLoss?()
        try require(model.waitingForLidProtection, "A lost connection continued to show lid protection.")
        try await waitUntil { !model.waitingForLidProtection }
        try require(ownsSystemAssertion() && helper.ends == 0, "Backlight retries interrupted the session.")
        panel.offline = false
        model.keepDisplayOn = false
        try require(defaults.object(forKey: ClosedLidDisplay.defaultsKey) == nil, "The brightness restoration didn't retry.")
        await model.shutdown()
        try require(helper.ends == 1 && !ownsSystemAssertion(), "Shutdown didn't release the recovered session.")
    }

    private static func verifyScans() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Reliability.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false)
        model.automation.gracePeriod = .immediately
        model.duration = .automatic
        model.setAwake(true)
        let app = AutomationMatch(id: "app:editor", title: "Editor")
        let command = AutomationMatch(id: "command:job", title: "Job")
        let error = failure("Simulated process scan failure")
        model.applyAutomaticScan(matches: [command], error: nil, uptime: 0)
        model.applyAutomaticScan(matches: [app], error: error, uptime: 2)
        try require(model.automaticMatches == [app, command] && ownsSystemAssertion(), "A scan error discarded a match.")
        model.applyAutomaticScan(matches: [app], error: error, uptime: 12)
        try require(model.automaticMatches == [app] && ownsSystemAssertion(), "A persistent process error affected an app rule.")
        model.applyAutomaticScan(matches: [], error: error, uptime: 14)
        try require(!ownsSystemAssertion(), "A terminated app kept an immediate-release session active.")
        model.automation.gracePeriod = .thirtySeconds
        model.applyAutomaticScan(matches: [command], error: nil, uptime: 16)
        model.applyAutomaticScan(matches: [], error: error, uptime: 18)
        model.applyAutomaticScan(matches: [], error: error, uptime: 28)
        try require(model.automaticMatches.isEmpty && ownsSystemAssertion(), "The retry window bypassed the user's release delay.")
        model.applyAutomaticScan(matches: [command], error: nil, uptime: 30)
        try require(model.automaticMonitoringError == nil && model.automaticMatches == [command], "Monitoring didn't recover.")
        await model.shutdown()
    }

    private static func verifyCommandTimeout() throws {
        let runner = PowerSettings()
        let stalled = Process()
        stalled.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stalled.arguments = ["10"]
        let start = ContinuousClock.now
        do {
            _ = try runner.runBounded(stalled, timeout: 0.2)
            throw failure("A blocked command returned success.")
        } catch where (error as NSError).domain == HelperIdentity.service {
            try require(ContinuousClock.now - start < .seconds(3), "A command blocked the watchdog.")
        }
        let next = Process()
        next.executableURL = URL(fileURLWithPath: "/bin/echo")
        next.arguments = ["recovered"]
        let output = try runner.runBounded(next)
        try require(output == "recovered\n", "A command timeout prevented recovery.")
    }

    private static func simulated(_ defaults: UserDefaults, _ mac: TestMac, _ helper: TestHelper,
                                  monitor: AutomaticActivityMonitor? = nil) -> AwakeModel {
        defaults.set(true, forKey: "closedLidEnabled")
        if defaults.object(forKey: "agentAdaptersApproved") == nil { defaults.set(true, forKey: "agentAdaptersApproved") }
        return AwakeModel(defaults: defaults, monitorAutomatically: monitor != nil, helper: helper, display: mac,
                          lid: mac, assertions: mac, activityMonitor: monitor, thermalStateProvider: { .nominal },
                          powerSourceProvider: { PowerSourceState(source: mac.power) })
    }

    private static func verifyHandoff() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Handoff.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        mac.isClosed = true
        let model = simulated(defaults, mac, helper)
        model.duration = .fifteenMinutes
        model.countdownEndAction = .setToAuto
        model.setAwake(true)
        try await waitUntil { helper.attempts == 1 }
        let stops = mac.stops
        model.tick(at: model.deadline!)
        try require(model.isAutoSession && model.isAwake && mac.stops == stops, "Timer released before the first scan.")
        model.applyAutomaticScan(matches: [], error: failure("Scan failed"))
        try require(model.isAwake, "A transient failure broke the handoff.")
        model.applyAutomaticScan(matches: [AutomationMatch(id: "agent:Codex", title: "Codex")], error: nil)
        try require(mac.stops == stops && helper.ends == 0, "A matching handoff interrupted the lease.")
        model.duration = .oneHour
        model.duration = .automatic
        model.applyAutomaticScan(matches: [], error: nil)
        try require(!model.isAwake, "An empty first scan started a phantom grace period.")
        try await waitUntil { helper.ends == 1 }
        model.duration = .indefinitely
        try await waitUntil { helper.attempts >= 2 }
        try await Task.sleep(for: .milliseconds(2200))
        try require(mac.sleeps == 0, "A restarted session inherited a pending sleep request.")
        mac.isClosed = false
        await model.shutdown()
    }

    /// The handoff only extends a hold that exists, and only while some rule could match.
    private static func verifyHandoffLimits() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.HandoffLimits.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper)
        model.countdownEndAction = .setToAuto
        model.duration = .fifteenMinutes
        model.setAwake(true)
        model.powerAdapterOnly = true
        mac.power = .battery
        model.tick()
        model.tick(at: model.deadline!)
        mac.power = .powerAdapter
        model.tick()
        try require(model.isAutoSession && !model.isAwake, "A paused countdown held the Mac awake through the handoff.")

        model.duration = .fifteenMinutes
        model.automation.appsEnabled = false
        model.automation.agentsEnabled = false
        model.automation.commandsEnabled = false
        model.tick(at: model.deadline!)
        try require(model.isAutoSession && !model.isAwake, "The handoff waited for rules that are all off.")
        await model.shutdown()
    }

    /// Every update redraws the menu bar item, so checks that find nothing new mustn't send one.
    private static func verifyUpdates() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Updates.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper)
        model.duration = .oneHour
        model.setAwake(true)
        try await waitUntil { !model.waitingForLidProtection }
        try await Task.sleep(for: AwakeModel.lidWarningDelay + .milliseconds(200))
        var updates = 0
        let observer = model.objectWillChange.sink { updates += 1 }
        defer { observer.cancel() }
        let attempts = helper.attempts
        model.tick()
        try await waitUntil { helper.attempts > attempts }
        try await Task.sleep(for: .milliseconds(100))
        try require(updates == 0, "An unchanged session sent \(updates) updates.")
        helper.onConnectionLoss?()
        try require(updates > 0 && model.waitingForLidProtection, "Losing lid protection didn't update the menu.")

        model.duration = .automatic
        let match = [AutomationMatch(id: "agent:Codex", title: "Codex")]
        model.applyAutomaticScan(matches: match, error: nil)
        try await waitUntil { !model.waitingForLidProtection }
        try await Task.sleep(for: AwakeModel.lidWarningDelay + .milliseconds(200))
        updates = 0
        model.applyAutomaticScan(matches: match, error: nil)
        try require(updates == 0, "An unchanged Auto check sent \(updates) updates.")
        model.applyAutomaticScan(matches: [], error: nil)
        try require(updates > 0, "A finished agent didn't update the menu.")
        await model.shutdown()
    }

    /// Custom times are saved, stay different from each other, and leave a running countdown alone.
    private static func verifyTimerChoices() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Choices.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper)
        try require(model.timerChoices == SessionDuration.defaultTimes, "The default times changed.")
        model.selectDuration(.thirtyMinutes)
        model.setAwake(true)
        let deadline = model.deadline!, custom = SessionDuration(minutes: 45)!
        try require(model.setTimerChoice(custom, at: 1) && model.duration == custom, "The selected button didn't take its new time.")
        try require(model.deadline == deadline && model.isAwake, "Editing a time changed the running countdown.")
        try require(!model.setTimerChoice(.oneHour, at: 1) && !model.setTimerChoice(.automatic, at: 1), "A repeated or unlimited time was accepted.")
        model.selectDuration(custom)
        try require(model.deadline!.timeIntervalSinceNow > 44 * 60, "Pressing the edited button didn't use its new time.")
        await model.shutdown()
        let restored = simulated(defaults, TestMac(), TestHelper())
        try require(restored.timerChoices == [.fifteenMinutes, custom, .oneHour, .twoHours] && restored.duration == custom, "Custom times weren't restored.")
        await restored.shutdown()
        for saved in [[900, 900, 3600, 7200], [900, 1800], [900, 1800, 3600, 61]] {
            defaults.set(saved, forKey: "timerChoices")
            let model = simulated(defaults, TestMac(), TestHelper())
            try require(model.timerChoices == SessionDuration.defaultTimes && model.duration == .fifteenMinutes, "Unusable saved times weren't replaced.")
            await model.shutdown()
        }
    }

    /// Pressing the selected time again restarts its countdown without a gap in the hold.
    private static func verifyRestart() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Restart.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper)
        model.selectDuration(.fifteenMinutes)
        model.selectDuration(.fifteenMinutes)
        try require(!model.hasActiveSession, "Choosing a time started a session.")
        model.setAwake(true)
        let first = model.deadline!, stops = mac.stops
        try await Task.sleep(for: .milliseconds(200))
        model.selectDuration(.fifteenMinutes)
        try require(model.deadline! >= first + 0.2 && model.isAwake && mac.stops == stops, "The countdown didn't restart cleanly.")
        model.tick(at: first)
        try require(model.isAwake, "The earlier countdown still ended the session.")
        model.selectDuration(.automatic)
        model.applyAutomaticScan(matches: [AutomationMatch(id: "agent:Codex", title: "Codex")], error: nil)
        model.selectDuration(.automatic)
        try require(model.isAwake && !model.automaticMatches.isEmpty, "Choosing Auto again interrupted it.")
        await model.shutdown()
    }

    /// Starting a hold shouldn't flash "Keep lid open" while the helper confirms, but real problems must show.
    private static func verifyLidWarning() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.LidWarning.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper)
        model.duration = .automatic
        model.setAwake(true)
        try require(model.isWaitingForMatch, "Auto Awake didn't show that it was waiting during its first check.")
        model.applyAutomaticScan(matches: [], error: nil)
        try require(!model.isAwake && model.isWaitingForMatch, "Auto Awake without a match kept the Mac awake.")

        helper.renewalDelay = .milliseconds(300)
        model.duration = .fifteenMinutes
        try require(model.isAwake && model.waitingForLidProtection, "Protection was reported before the helper replied.")
        while model.waitingForLidProtection {
            try require(!model.showsLidWarning, "Switching from Auto to a duration flashed the lid warning.")
            try await Task.sleep(for: .milliseconds(10))
        }
        helper.onConnectionLoss?()
        try require(model.showsLidWarning, "Losing the helper didn't warn immediately.")
        try await waitUntil { !model.waitingForLidProtection }

        model.setAwake(false)
        try await waitUntil { helper.ends == 1 }
        helper.renewalDelay = .milliseconds(1600)
        let started = ContinuousClock.now
        model.setAwake(true)
        try await waitUntil { model.showsLidWarning }
        try require(ContinuousClock.now - started >= AwakeModel.lidWarningDelay && model.waitingForLidProtection,
                    "A slow helper warned too early or too late.")
        try await waitUntil { !model.showsLidWarning }
        try require(!model.waitingForLidProtection, "The warning cleared before the helper replied.")

        model.setAwake(false)
        try await waitUntil { helper.ends == 2 }
        helper.renewalDelay = nil
        helper.failRenewal = true
        let failed = ContinuousClock.now
        model.setAwake(true)
        try await waitUntil { model.showsLidWarning }
        try require(ContinuousClock.now - failed < AwakeModel.lidWarningDelay, "A helper failure waited to warn.")
        await model.shutdown()
    }

    private static func verifyLanguage() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Language.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func saved() -> [String]? { defaults.persistentDomain(forName: suite)?[AppLanguage.defaultsKey] as? [String] }
        let model = AwakeModel(defaults: defaults, languageDomain: suite, monitorAutomatically: false)
        try require(model.language == .system && saved() == nil, "The system's languages were read as an app choice.")
        model.language = .korean
        try require(saved() == ["ko"], "The language choice wasn't saved.")
        defaults.set(["en-KR"], forKey: AppLanguage.defaultsKey) // As System Settings saves it.
        model.refreshServices()
        try require(model.language == .english && saved() == ["en-KR"], "A choice from System Settings was missed or rewritten.")
        model.language = .system
        try require(saved() == nil, "System Default left an app language behind.")
        await model.shutdown()
    }

    private static func verifyAgents() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Installed.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var installed: Set<AgentProduct> = [.codex]
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false, installedAgents: { installed })
        try require(model.installedAgents == [.codex], "Installed agents weren't found at launch.")
        model.automation.disabledAgents = [.pi]
        installed = [.codex, .pi]
        model.refreshAgents()
        try require(model.installedAgents == [.codex, .pi] && model.automation.disabledAgents == [.pi],
                    "A newly installed agent wasn't found, or lost its saved choice.")
        await model.shutdown()
    }

    /// Without the plugin, no agent counts, while other rules keep working.
    private static func verifyPlugin() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Plugin.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "agentAdaptersApproved")
        let model = simulated(defaults, TestMac(), TestHelper(), monitor: AutomaticActivityMonitor(
            capture: { [RunningProcessInfo(id: 10, parentID: 1, executablePath: "/bin/job", arguments: [])] },
            customAgents: CustomAgentMonitor(run: { _ in .working })))
        model.automation.gracePeriod = .immediately
        model.automation.appsEnabled = false
        model.automation.commandsEnabled = false
        let agent = CustomAgentRule(name: "Aider", script: "exit 0")
        model.saveCustomAgent(agent)
        model.duration = .automatic
        model.setAwake(true)
        try require(!model.isPluginInstalled && !model.isAwake && !model.isWaitingForMatch, "Agents were watched without the plugin.")
        let command = CommandRule(command: "job")
        model.automation.commands = [command]
        model.automation.commandsEnabled = true
        try await waitUntil { model.automaticMatches.map(\.id) == ["command:\(command.id)"] }
        model.installPlugin()
        try await waitUntil { model.automaticMatches.contains { $0.id == agent.matchID } }
        try require(model.automation.agentsEnabled, "Installing the plugin lost the saved choice.")
        model.removePlugin()
        try require(!model.automaticMatches.contains { $0.id == agent.matchID } && model.isAwake, "Removing the plugin kept an agent, or dropped a command.")
        await model.shutdown()
    }

    private static func verifyDock() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Dock.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = TestMac(), helper = TestHelper()
        mac.isClosed = true
        let model = simulated(defaults, mac, helper)
        model.setAwake(true)
        try await waitUntil { helper.attempts == 1 }
        try require(mac.display && mac.activity && mac.backlight == 0, "Undocked protection was lost.")
        mac.onlineDisplays = .both
        mac.offline = true
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try require(!mac.display && !mac.activity && model.errorMessage != nil, "A restore error forced the dock awake.")
        mac.offline = false
        model.keepDisplayOn = true
        try require(mac.display && !mac.activity && mac.backlight == 0.5, "Docked display preference was ignored.")
        model.keepDisplayOn = false
        mac.onlineDisplays = .builtInOnly
        model.tick()
        mac.isClosed = false // No lid event. Screen and wake notifications must re-read it.
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try require(mac.backlight == 0.5 && !mac.activity && !mac.display, "Missed lid opening left the panel dark.")
        mac.isClosed = true
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try require(mac.backlight == 0 && mac.activity, "Wake used stale lid state.")
        mac.isClosed = false
        model.tick()
        try require(mac.backlight == 0.5 && !mac.display, "The periodic refresh used stale lid state.")
        mac.isClosed = true
        mac.onlineDisplays = .externalOnly
        model.powerAdapterOnly = true
        mac.power = .battery
        model.tick()
        try await waitUntil { helper.ends == 1 }
        mac.power = .powerAdapter
        await model.shutdown()
        try require(mac.sleeps == 0, "A temporary loss of dock power requested system sleep.")
    }

    private static func verifyCleanup() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Cleanup.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        enum Scenario: CaseIterable { case quit, missingReply, rejected, queryFailed, unknownPower, reconnect }
        for scenario in Scenario.allCases {
            defaults.removePersistentDomain(forName: suite)
            let mac = TestMac(), helper = TestHelper()
            mac.isClosed = true
            helper.failRenewal = scenario == .missingReply || scenario == .rejected
            helper.releasedLease = scenario != .rejected
            let model = simulated(defaults, mac, helper)
            model.setAwake(true)
            try await waitUntil { helper.attempts == 1 }
            if scenario == .queryFailed { mac.onlineDisplays = .unknown }
            if scenario == .unknownPower { mac.onlineDisplays = .externalOnly; mac.power = .unknown }
            if scenario != .quit {
                model.setAwake(false)
                try await waitUntil { helper.ends == 1 }
            }
            if scenario == .reconnect { mac.onlineDisplays = .externalOnly }
            await model.shutdown()
            let expected = scenario == .quit || scenario == .missingReply ? 1 : 0
            try require(helper.ends == 1 && mac.sleeps == expected, "Wrong sleep decision for \(scenario).")
        }
    }

    private static func verifyStalledScan() async throws {
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.Scan.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // No callback at all during a countdown handoff must still release on time.
        let pendingHelper = TestHelper()
        let pending = simulated(defaults, TestMac(), pendingHelper)
        pending.duration = .fifteenMinutes
        pending.countdownEndAction = .setToAuto
        pending.setAwake(true)
        pending.tick(at: pending.deadline!)
        try require(pending.isAwake, "A pending handoff dropped its hold.")

        let first = DispatchSemaphore(value: 1), resume = DispatchSemaphore(value: 0)
        defer { first.signal(); resume.signal() }
        let monitor = AutomaticActivityMonitor {
            guard first.wait(timeout: .now()) == .success else { return [] }
            _ = resume.wait(timeout: .now() + 25)
            return [RunningProcessInfo(id: 10, parentID: 1, executablePath: "/bin/job", arguments: [])]
        }
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper, monitor: monitor)
        let rule = CommandRule(command: "job")
        model.automation.agentsEnabled = false
        model.automation.commands = [rule]
        model.automation.gracePeriod = .immediately
        model.duration = .automatic
        model.setAwake(true)
        model.applyAutomaticScan(matches: [AutomationMatch(id: "command:\(rule.id)", title: "job")], error: nil)
        try await waitUntil { model.automaticMonitoringError != nil }
        try require(model.isAwake, "A slow scan bypassed the retry window.")
        try await waitUntil { !model.isAwake && helper.ends == 1 && !pending.isAwake && pendingHelper.ends == 1 }
        await pending.shutdown()
        let renewals = helper.attempts
        resume.signal()
        try await waitUntil { model.automaticMonitoringError == nil }
        try require(!model.isAwake && helper.attempts == renewals, "A stale result resumed the hold.")
        await model.shutdown()
    }

    /// Scripts answer slower than process scans, and must neither drop a handoff nor hold sleep after failing.
    private static func verifyCustomAgents() async throws {
        final class Fixture: @unchecked Sendable {
            private let lock = NSLock()
            private var _result: CustomAgentResult?
            private var _runs = 0
            private var _uptime: TimeInterval = 0
            var result: CustomAgentResult? { get { lock.withLock { _result } } set { lock.withLock { _result = newValue } } }
            var uptime: TimeInterval { get { lock.withLock { _uptime } } set { lock.withLock { _uptime = newValue } } }
            var runs: Int { lock.withLock { _runs } }
            func run() async -> CustomAgentResult {
                lock.withLock { _runs += 1 }
                while true {
                    if let result { return result }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
        let suite = FileManager.default.temporaryDirectory.path + "/Ceylon.CustomAgents.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = Fixture()
        let monitor = AutomaticActivityMonitor(capture: { [] }, customAgents: CustomAgentMonitor(run: { _ in await fixture.run() },
                                                                                                uptime: { fixture.uptime }))
        let mac = TestMac(), helper = TestHelper()
        let model = simulated(defaults, mac, helper, monitor: monitor)
        let rule = CustomAgentRule(name: "Aider", script: "exit 0")
        model.automation.gracePeriod = .immediately
        model.saveCustomAgent(rule)
        model.duration = .fifteenMinutes
        model.countdownEndAction = .setToAuto
        model.setAwake(true)
        try require(fixture.runs == 0, "A script ran outside Auto Awake.")
        let stops = mac.stops
        model.tick(at: model.deadline!)
        try await waitUntil { fixture.runs == 1 }
        try await Task.sleep(for: .milliseconds(300))
        try require(model.isAutoSession && model.isAwake, "The handoff ended before the script answered.")
        fixture.result = .working
        try await waitUntil { model.automaticMatches.map(\.id) == [rule.matchID] }
        try require(model.isAwake && mac.stops == stops, "A working custom agent interrupted the hold.")

        fixture.result = .failed("Simulated script error")
        fixture.uptime = 10
        try await waitUntil { model.customAgentFailures[rule.id] == "Simulated script error" }
        try require(model.isAwake, "One failed script run ended the hold.")
        fixture.uptime = 20
        try await waitUntil { !model.isAwake && model.automaticMatches.isEmpty }
        fixture.result = .working
        fixture.uptime = 30
        try await waitUntil { model.isAwake && model.customAgentFailures.isEmpty }

        model.automation.customAgents[0].isEnabled = false
        try require(!model.isAwake && model.automaticMatches.isEmpty, "Turning off a custom agent kept the Mac awake.")
        let runs = fixture.runs
        fixture.uptime = 40
        try await Task.sleep(for: .milliseconds(2200))
        try require(fixture.runs == runs, "A disabled custom agent's script kept running.")

        model.applyAutomaticScan(matches: [AutomationMatch(id: AgentProduct.codex.matchID, title: "Codex")], error: nil)
        try require(model.isAwake, "A built-in agent didn't match.")
        model.automation.disabledAgents = [.codex]
        try require(!model.isAwake, "Turning off a built-in agent kept the Mac awake.")
        await model.shutdown()
    }

    private static func ownsSystemAssertion() -> Bool {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let owners = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return (owners[NSNumber(value: getpid())] ?? []).contains {
            $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleSystemSleep
        }
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            try require(ContinuousClock.now < deadline, "Timed out waiting for the session state.")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw failure(message) }
    }
}
