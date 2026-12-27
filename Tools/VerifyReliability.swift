// Run via Tools/verify-reliability.sh. --simulated skips checks that hold live IOKit assertions.
import AppKit
import Combine
import IOKit.pwr_mgt
import ServiceManagement

@MainActor
private final class TestHelper: ClosedLidHelper {
    var status = SMAppService.Status.enabled
    var registrationStatus: SMAppService.Status?
    var registrationFails = false
    var approvalRequests = 0
    var onConnectionLoss: (() -> Void)?
    var failRenewal = false
    var renewalDelay: Duration?
    var releasedLease = true
    var attempts = 0
    var ends = 0
    var disconnects = 0

    func register() throws {
        if status == .notRegistered || status == .notFound {
            if let registrationStatus { status = registrationStatus }
            if registrationFails { throw failure("Simulated registration failure") }
        }
    }
    func openApprovalSettings() { approvalRequests += 1 }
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
            _ = try PowerSettings().isSleepDisabled() // Read the live listing, without changing it.
            try await verifyLease()
            try await verifyScans()
        }
        try verifyCommandTimeout()
        try await verifyHandoff()
        try await verifyHandoffLimits()
        try await verifyUpdates()
        try await verifyRestart()
        try await verifyTimerChoices()
        try await verifyHelperApproval()
        try await verifyLidWarning()
        try await verifyAgents()
        try await verifyPlugin()
        try await verifyFirstAdapter()
        try await verifyPluginRecovery()
        try await verifyTemporaryApp()
        try await verifyWithdrawnUpdate()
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
        model.tick(at: model.countdownEnd!)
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
        model.tick(at: model.countdownEnd!)
        mac.power = .powerAdapter
        model.tick()
        try require(model.isAutoSession && !model.isAwake, "A paused countdown held the Mac awake through the handoff.")

        model.duration = .fifteenMinutes
        model.automation.appsEnabled = false
        model.automation.agentsEnabled = false
        model.automation.commandsEnabled = false
        model.tick(at: model.countdownEnd!)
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
        try require(restored.timerChoices == [.tenMinutes, custom, .oneHour, .twoHours] && restored.duration == custom, "Custom times weren't restored.")
        await restored.shutdown()
        defaults.removeObject(forKey: "timerChoices")
        defaults.set(900, forKey: "duration")
        let upgraded = simulated(defaults, TestMac(), TestHelper())
        upgraded.setAwake(true)
        try require(upgraded.timerChoices.first == .fifteenMinutes && upgraded.duration == .fifteenMinutes &&
                    (upgraded.deadline?.timeIntervalSinceNow ?? 0) > 899, "The saved 1.0 countdown was shortened.")
        upgraded.selectDuration(.oneHour)
        await upgraded.shutdown()
        let reopened = simulated(defaults, TestMac(), TestHelper())
        try require(reopened.timerChoices.first == .fifteenMinutes && reopened.duration == .oneHour, "The migrated button disappeared.")
        await reopened.shutdown()
        defaults.set(custom.rawValue, forKey: "duration")
        for saved in [[900, 900, 3600, 7200], [900, 1800], [900, 1800, 3600, 61]] {
            defaults.set(saved, forKey: "timerChoices")
            let model = simulated(defaults, TestMac(), TestHelper())
            try require(model.timerChoices == SessionDuration.defaultTimes && model.duration == .tenMinutes, "Unusable saved times weren't replaced.")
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
        let first = model.countdownEnd!, stops = mac.stops
        try await Task.sleep(for: .milliseconds(200))
        model.selectDuration(.fifteenMinutes)
        try require(model.countdownEnd! >= first + .milliseconds(200) && model.isAwake && mac.stops == stops, "The countdown didn't restart cleanly.")
        let newEnd = model.countdownEnd!
        for jump: TimeInterval in [3600, -3600] {
            let shifted = Date().addingTimeInterval(jump)
            model.tick(at: newEnd - .seconds(30), wallTime: shifted)
            try require(model.isAwake && model.countdownEnd == newEnd && model.deadline == shifted + 30,
                        "A clock change altered the remaining time.")
        }
        model.tick(at: first)
        try require(model.isAwake, "The earlier countdown still ended the session.")
        model.selectDuration(.automatic)
        model.applyAutomaticScan(matches: [AutomationMatch(id: "agent:Codex", title: "Codex")], error: nil)
        model.selectDuration(.automatic)
        try require(model.isAwake && !model.automaticMatches.isEmpty, "Choosing Auto again interrupted it.")
        model.automation.gracePeriod = .thirtySeconds
        model.applyAutomaticScan(matches: [], error: nil)
        let ended = ContinuousClock.now
        model.tick(at: ended + .seconds(29), wallTime: Date() + 3600)
        try require(model.isAwake, "A forward clock change shortened the release delay.")
        model.tick(at: ended + .seconds(31), wallTime: Date() - 3600)
        try require(!model.isAwake && model.isAutoSession, "A backward clock change extended the release delay.")
        await model.shutdown()
    }

    private static func verifyHelperApproval() async throws {
        let suite = "Ceylon.Approval.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let helper = TestHelper()
        helper.status = .notRegistered
        helper.registrationFails = true
        let mac = TestMac()
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false, helper: helper, display: mac, lid: mac, assertions: mac)
        model.setClosedLid(true)
        helper.status = .enabled
        model.refreshServices()
        try require(!model.closedLidEnabled && helper.approvalRequests == 0 && model.errorMessage != nil,
                    "A registration failure left a pending request.")
        helper.status = .notRegistered
        helper.registrationStatus = .requiresApproval
        model.errorMessage = nil
        model.setClosedLid(true)
        try require(!model.closedLidEnabled && helper.approvalRequests == 1 && model.errorMessage == nil,
                    "A thrown registration skipped approval.")
        helper.status = .enabled
        model.refreshServices()
        try require(model.closedLidEnabled && model.heatProtectionEnabled, "Approval lost the user's choice.")
        await model.shutdown()

        helper.registrationFails = false
        helper.status = .notRegistered
        let reopened = simulated(defaults, TestMac(), helper)
        reopened.openHelperApproval()
        try require(reopened.closedLidEnabled && helper.status == .requiresApproval && helper.approvalRequests == 2,
                    "The approval button didn't register a missing helper.")
        reopened.setClosedLid(false)
        helper.status = .enabled
        reopened.refreshServices()
        try require(!reopened.closedLidEnabled, "Approval re-enabled a cancelled request.")
        await reopened.shutdown()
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
        try require(model.isWaitingForMatch, "Auto Mode didn't show that it was waiting during its first check.")
        model.applyAutomaticScan(matches: [], error: nil)
        try require(!model.isAwake && model.isWaitingForMatch, "Auto Mode without a match kept the Mac awake.")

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
        let mac = TestMac()
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false, helper: TestHelper(), display: mac,
                               lid: mac, assertions: mac, installedAgents: { installed }, agentInstaller: nil)
        try require(model.installedAgents == [.codex], "Installed agents weren't found at launch.")
        model.automation.disabledAgents = [.pi]
        installed = [.codex, .pi]
        model.refreshAgents()
        try require(model.installedAgents == [.codex, .pi] && model.automation.disabledAgents == [.pi],
                    "A newly installed agent wasn't found, or lost its saved choice.")
        model.installPlugin()
        model.duration = .automatic
        model.setAwake(true)
        model.applyAutomaticScan(matches: [AutomationMatch(id: AgentProduct.hermes.matchID, title: AgentProduct.hermes.title)], error: nil)
        model.refreshAgents()
        try require(model.installedAgents.contains(.hermes), "An active Hermes gateway wasn't offered in Settings.")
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

    /// In 1.0, a Mac with Codex and OpenClaw could have consent but no files to install.
    private static func verifyFirstAdapter() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Ceylon.FirstAdapter.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let installer = AgentIntegrationInstaller(home: home, resources: URL(fileURLWithPath: "AgentIntegrations"),
                                                   executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        try FileManager.default.createDirectory(at: installer.root(for: .openClaw), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: installer.openClawSettings)
        var rules = AutomationConfiguration()
        rules.appsEnabled = false
        rules.commandsEnabled = false
        rules.setCustomAgent(name: "Working", script: "exit 0")
        defaults.set(try JSONEncoder().encode(rules), forKey: "automation")
        let mac = TestMac()
        for approved in [false, true] {
            if approved { defaults.set(true, forKey: "agentAdaptersApproved") }
            let monitor = AutomaticActivityMonitor(capture: { [] }, customAgents: CustomAgentMonitor(run: { _ in .working }))
            let model = AwakeModel(defaults: defaults, helper: TestHelper(), display: mac, lid: mac, assertions: mac,
                                   activityMonitor: monitor, installedAgents: { [.codex, .openClaw] }, agentInstaller: installer)
            model.duration = .automatic
            model.setAwake(true)
            if approved {
                try require(installer.installedTools == [.openClaw], "Auto skipped the first approved adapter.")
                try await waitUntil { model.automaticMatches.contains { $0.title == "Working" } && model.isAwake }
                model.removePlugin()
                try require(installer.installedTools.isEmpty && !model.isPluginInstalled, "Auto reinstalled the removed plugin.")
            } else {
                try require(installer.installedTools.isEmpty && !model.isPluginApproved && !model.isAwake, "Auto assumed consent.")
            }
            await model.shutdown()
        }
    }

    private static func verifyPluginRecovery() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Ceylon.PluginRecovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let installer = AgentIntegrationInstaller(home: home, resources: URL(fileURLWithPath: "AgentIntegrations"),
                                                   executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        try FileManager.default.createDirectory(at: installer.root(for: .openClaw), withIntermediateDirectories: true)
        try Data(#"{"plugins":{"allow":["other"]}}"#.utf8).write(to: installer.openClawSettings)
        let mac = TestMac()
        func launch() -> AwakeModel {
            AwakeModel(defaults: defaults, monitorAutomatically: false, helper: TestHelper(), display: mac, lid: mac,
                       assertions: mac, installedAgents: { [.openClaw] }, agentInstaller: installer)
        }
        let model = launch()
        model.installPlugin()
        let valid = try Data(contentsOf: installer.openClawSettings)
        try require(model.isPluginInstalled && model.openClawPolicyBlocked && !model.automation.disabledAgents.contains(.openClaw),
                    "OpenClaw policy was ignored or changed the user's rule.")
        try (valid + Data("!".utf8)).write(to: installer.openClawSettings)
        model.removePlugin()
        try require(model.errorMessage != nil && model.canRemovePlugin && !model.isPluginApproved, "Cleanup couldn't be retried.")
        await model.shutdown()
        try valid.write(to: installer.openClawSettings)
        let reopened = launch()
        try require(!reopened.isPluginInstalled && reopened.canRemovePlugin, "Relaunch lost pending cleanup or restored consent.")
        reopened.removePlugin()
        try require(reopened.errorMessage == nil && !reopened.canRemovePlugin && installer.installedTools.isEmpty,
                    "Repairing settings didn't allow cleanup to finish.")
        await reopened.shutdown()
    }

    private static func verifyTemporaryApp() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Ceylon.TemporaryApp.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let resources = URL(fileURLWithPath: "AgentIntegrations")
        let installed = AgentIntegrationInstaller(home: home, resources: resources,
                                                  executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        let temporary = AgentIntegrationInstaller(home: home, resources: resources,
                                                  executable: URL(fileURLWithPath: "/Volumes/Ceylon/Ceylon.app/Contents/MacOS/Ceylon"))
        let tools: [AgentIntegrationInstaller.Tool] = [.cursor, .antigravity]
        for tool in tools { try FileManager.default.createDirectory(at: installed.root(for: tool), withIntermediateDirectories: true) }
        try installed.install()
        let before = try tools.map { try Data(contentsOf: installed.file(for: $0)) }
        let mac = TestMac()
        let model = AwakeModel(defaults: defaults, helper: TestHelper(), display: mac, lid: mac, assertions: mac,
                               activityMonitor: AutomaticActivityMonitor(capture: { [] }), installedAgents: { [.cursor, .antigravity] },
                               agentInstaller: temporary)
        model.duration = .automatic
        model.setAwake(true)
        model.installPlugin()
        let after = try tools.map { try Data(contentsOf: installed.file(for: $0)) }
        try require(before == after && model.errorMessage != nil, "A temporary app redirected existing hooks.")
        await model.shutdown()
    }

    /// The latest page points back to 1.0 and the cached 1.1 archive is gone.
    private final class WithdrawnRelease: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let latest = request.url?.lastPathComponent == "latest"
            let url = latest ? URL(string: "https://example.invalid/releases/tag/1.0")! : request.url!
            let response = HTTPURLResponse(url: url, statusCode: latest ? 200 : 404, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private static func verifyWithdrawnUpdate() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "Ceylon.Withdrawn.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WithdrawnRelease.self]
        let source = AppUpdateSource(repository: URL(string: "https://example.invalid")!, session: URLSession(configuration: config))
        let release = AppRelease(tag: "1.1", version: AppVersion("1.1")!)
        let updater = Updater(defaults: defaults, source: source, app: folder, version: "1.0", state: .available(release))
        let helper = TestHelper()
        let model = simulated(defaults, TestMac(), helper, monitor: AutomaticActivityMonitor(capture: {
            [RunningProcessInfo(id: 10, parentID: 1, executablePath: "/bin/job", arguments: [])]
        }))
        model.automation.agentsEnabled = false
        model.automation.appsEnabled = false
        model.automation.commands = [CommandRule(command: "job")]
        model.duration = .automatic
        model.setAwake(true)
        try await waitUntil { model.isAwake && helper.attempts > 0 && !model.waitingForLidProtection }
        let initialRenewals = helper.attempts
        let window = NSWindow(), sheet = NSWindow()
        window.alphaValue = 0
        sheet.alphaValue = 0
        window.beginSheet(sheet, completionHandler: nil)
        do {
            try updater.checkForOpenSheets(model: model)
            throw failure("An editor sheet didn't block the update.")
        } catch AppUpdateError.sheetOpen {}
        window.endSheet(sheet)
        try await waitUntil { sheet.sheetParent == nil && window.attachedSheet == nil }
        window.orderOut(nil)
        try updater.checkForOpenSheets(model: model)
        await updater.install(release, model: model)
        try require(updater.state == .failed(AppUpdateError.downloadFailed.localizedDescription),
                    "A withdrawn release didn't report its failure in Settings.")
        try require(updater.available == nil && !updater.isBusy, "Check Now wasn't restored after a failed download.")
        // Leave the error visible beyond the helper's 45-second lease in the extended check.
        if CommandLine.arguments.contains("--extended") {
            for _ in 0..<6 {
                try await Task.sleep(for: .seconds(10))
                try require(!model.automaticMatches.isEmpty && model.isAwake && !model.waitingForLidProtection,
                            "A visible update failure stalled Auto Mode.")
            }
            try require(helper.attempts >= initialRenewals + 5, "Renewals stalled after a failed update.")
        }
        model.tick()
        try await waitUntil { helper.attempts > initialRenewals }
        try require(model.isAwake && !model.hasShutDown && helper.ends == 0, "A failed download interrupted the session.")
        await updater.check(quietly: true)
        try require(updater.state == .upToDate, "A successful check left an earlier error on screen.")
        defaults.set(true, forKey: "updateReplacementFailed")
        Updater(defaults: defaults).reportPreviousFailure(to: model)
        try require(model.errorMessage == AppUpdateError.installFailed.localizedDescription &&
                    !defaults.bool(forKey: "updateReplacementFailed"), "A replacement failure was lost across restart.")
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
        pending.tick(at: pending.countdownEnd!)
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
        try require(fixture.runs == 0, "A script ran outside Auto Mode.")
        let stops = mac.stops
        model.tick(at: model.countdownEnd!)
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
