import AppKit
import Combine
import ServiceManagement

@MainActor
final class AwakeModel: ObservableObject {
    @Published private(set) var isAwake = false
    /// Calendar projection for the menu. Only the continuous deadline controls expiry.
    @Published private(set) var deadline: Date?
    var countdownEnd: ContinuousClock.Instant? { session.manualDeadline }
    @Published var errorMessage: String? {
        didSet { if let errorMessage { Log.app.error("\(Log.english(errorMessage), privacy: .public)") } }
    }
    @Published private(set) var closedLidEnabled = false
    /// Renewed every few seconds, so only a change in protection updates the views.
    private var confirmedLeaseUntil: TimeInterval? {
        willSet {
            let now = ProcessInfo.processInfo.systemUptime
            if confirmedLeaseUntil.map({ $0 > now }) != newValue.map({ $0 > now }) { objectWillChange.send() }
        }
    }
    var waitingForLidProtection: Bool {
        isAwake && closedLidEnabled && (confirmedLeaseUntil ?? 0) <= ProcessInfo.processInfo.systemUptime
    }
    /// The helper normally confirms within a fraction of a second, so a starting session warns only if it takes
    /// longer. Failures and lost connections warn immediately.
    var showsLidWarning: Bool { waitingForLidProtection && !isLidWarningDelayed }
    static let lidWarningDelay: Duration = .seconds(1)
    @Published private var isLidWarningDelayed = false
    @Published private(set) var helperStatus = SMAppService.Status.notRegistered
    @Published private(set) var launchAtLogin = false
    @Published private(set) var automaticMatches: [AutomationMatch] = []
    @Published private(set) var automaticMonitoringError: String?
    @Published private(set) var thermalState: ProcessInfo.ThermalState
    @Published private(set) var powerSource: PowerSourceState
    /// Why custom agent scripts are failing, by rule.
    @Published private(set) var customAgentFailures: [UUID: String] = [:]
    /// Built-in agents found on this Mac, which are the ones Settings offers.
    @Published private(set) var installedAgents: Set<AgentProduct> = []
    /// Installed agents that report their activity through the plugin and have a configuration folder for it.
    var pluginTools: [AgentIntegrationInstaller.Tool] {
        availablePluginTools.filter { installedAgents.contains($0.product) }
    }
    /// Agent detection is off without the plugin, including agents it changes nothing for, such as Codex.
    var isPluginInstalled: Bool { isPluginApproved && (pluginTools.isEmpty || !installedPluginTools.isEmpty) }
    /// Consent is revoked immediately, even when a damaged configuration needs another cleanup attempt.
    var canRemovePlugin: Bool { isPluginApproved || hasPluginRemnants }
    @Published private var hasPluginRemnants = false
    /// Warn about the policy without suppressing live signals if OpenClaw's settings change externally.
    @Published private(set) var openClawPolicyBlocked = false
    private var pluginRemovalError: String?
    /// Both startup and Auto Mode can refresh hooks before the move prompt has been answered.
    private var canInstallPlugin: Bool {
        guard let agentInstaller else { return true }
        return ApplicationsFolder.isInstalled(agentInstaller.executable)
    }
    /// The rules in effect.
    private var activeRules: AutomationConfiguration {
        var rules = automation
        if !isPluginInstalled { rules.agentsEnabled = false }
        return rules
    }
    @Published private var availablePluginTools: [AgentIntegrationInstaller.Tool] = []
    @Published private(set) var installedPluginTools: [AgentIntegrationInstaller.Tool] = []
    /// The plugin changes other apps' configuration, so it's installed only after the user agrees.
    @Published private(set) var isPluginApproved = false
    @Published private var session = KeepAwakeSession()
    @Published private var hasCheckedAutomation = false

    @Published var automation: AutomationConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(automation) { defaults.set(data, forKey: "automation") }
            configureAutomation()
        }
    }

    var hasActiveSession: Bool { session.duration != nil }
    var isManuallyAwake: Bool { session.isManual }
    var isAutoSession: Bool { session.isAutomatic }
    var isHeatProtectionActive: Bool {
        guard heatProtectionEnabled else { return false }
        switch thermalState {
        case .nominal, .fair: return false
        case .serious, .critical: return true
        @unknown default: return true
        }
    }
    var pauseReason: KeepAwakePauseReason? {
        if isHeatProtectionActive { return .heatProtection }
        return PowerProtectionPolicy(powerAdapterOnly: powerAdapterOnly,
                                     lowBatteryProtectionEnabled: lowBatteryProtectionEnabled,
                                     lowBatteryThreshold: lowBatteryThreshold).pauseReason(for: powerSource)
    }
    /// Auto Mode is on and working, but nothing matches yet. Includes the first check, which usually takes a moment.
    var isWaitingForMatch: Bool {
        isAutoSession && !isAwake && pauseReason == nil && activeRules.hasEnabledConditions &&
            automaticMonitoringError == nil && automaticMatches.isEmpty
    }
    var automationStatus: String {
        if !isAutoSession { return String(localized: "Off") }
        if !activeRules.hasEnabledConditions { return String(localized: "No conditions enabled") }
        if let pauseReason { return pauseReason.automationStatus }
        if automaticMonitoringError != nil { return String(localized: "Process monitoring unavailable") }
        if !hasCheckedAutomation { return String(localized: "Checking…") }
        if !automaticMatches.isEmpty { return isAwake ? String(localized: "Keeping awake") : String(localized: "Unable to keep awake") }
        if session.isAutomatic(at: .now) { return String(localized: "Loading") }
        return String(localized: "Waiting")
    }

    @Published var duration: SessionDuration {
        didSet {
            defaults.set(duration.rawValue, forKey: "duration")
            if hasActiveSession && duration != oldValue && !keepsSession { setAwake(true) }
        }
    }
    /// The four times the menu offers besides Auto and no limit. All different.
    @Published private(set) var timerChoices: [SessionDuration]
    private var keepsSession = false

    /// Changes one of the menu's times. Returns false if another button already has it.
    /// A running session keeps its countdown, and the new time applies from the next start or press.
    func setTimerChoice(_ choice: SessionDuration, at index: Int) -> Bool {
        guard timerChoices.indices.contains(index), choice.isTimed else { return false }
        let previous = timerChoices[index]
        guard choice != previous else { return true }
        guard !timerChoices.contains(choice) else { return false }
        timerChoices[index] = choice
        defaults.set(timerChoices.map(\.rawValue), forKey: "timerChoices")
        if duration == previous {
            keepsSession = true
            duration = choice
            keepsSession = false
        }
        return true
    }

    private static func savedTimerChoices(_ defaults: UserDefaults) -> [SessionDuration] {
        // 1.0 saved the selected time but only wrote the buttons when someone customized them.
        if defaults.object(forKey: "timerChoices") == nil, defaults.integer(forKey: "duration") == SessionDuration.fifteenMinutes.rawValue {
            let choices = [SessionDuration.fifteenMinutes, .thirtyMinutes, .oneHour, .twoHours]
            defaults.set(choices.map(\.rawValue), forKey: "timerChoices")
            return choices
        }
        let saved = (defaults.array(forKey: "timerChoices") as? [Int] ?? []).compactMap(SessionDuration.init(rawValue:)).filter(\.isTimed)
        return saved.count == SessionDuration.defaultTimes.count && Set(saved).count == saved.count ? saved : SessionDuration.defaultTimes
    }

    @Published var keepDisplayOn: Bool {
        didSet {
            defaults.set(keepDisplayOn, forKey: "keepDisplayOn")
            if isAwake { updateDisplayState() }
        }
    }
    @Published var heatProtectionEnabled: Bool {
        didSet {
            defaults.set(heatProtectionEnabled, forKey: "heatProtectionEnabled")
            updatePowerState()
        }
    }
    @Published var lowBatteryProtectionEnabled: Bool {
        didSet {
            defaults.set(lowBatteryProtectionEnabled, forKey: "lowBatteryProtectionEnabled")
            updatePowerState()
        }
    }
    @Published var lowBatteryThreshold: LowBatteryThreshold {
        didSet {
            defaults.set(lowBatteryThreshold.rawValue, forKey: "lowBatteryThreshold")
            updatePowerState()
        }
    }
    @Published var powerAdapterOnly: Bool {
        didSet {
            defaults.set(powerAdapterOnly, forKey: "powerAdapterOnly")
            updatePowerState()
        }
    }
    @Published var endSessionOnSleep: Bool {
        didSet { defaults.set(endSessionOnSleep, forKey: "endSessionOnSleep") }
    }
    @Published var showMenuBarCountdown: Bool {
        didSet { defaults.set(showMenuBarCountdown, forKey: "showMenuBarCountdown") }
    }
    /// Applies when Ceylon next opens, as macOS reads an app's language only at launch.
    @Published var language: AppLanguage {
        didSet {
            // A matching value may have come from System Settings, which also saves a region. Leave it alone.
            guard language != savedLanguage else { return }
            if let preferences = language.preferences { defaults.set(preferences, forKey: AppLanguage.defaultsKey) }
            else { defaults.removeObject(forKey: AppLanguage.defaultsKey) }
        }
    }
    var languageNeedsRelaunch: Bool {
        let system = CFPreferencesCopyValue(AppLanguage.defaultsKey as CFString, kCFPreferencesAnyApplication,
                                            kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        return language.localization(systemPreferences: system ?? []) != Bundle.main.preferredLocalizations.first
    }
    private var savedLanguage: AppLanguage { Self.savedLanguage(defaults, domain: languageDomain) }
    /// Reads only the app's own preferences. A normal lookup would fall back to the system's languages.
    private static func savedLanguage(_ defaults: UserDefaults, domain: String?) -> AppLanguage {
        AppLanguage(preferences: domain.flatMap { defaults.persistentDomain(forName: $0) }?[AppLanguage.defaultsKey] as? [String])
    }
    @Published var countdownEndAction: CountdownEndAction {
        didSet { defaults.set(countdownEndAction.rawValue, forKey: "countdownEndAction") }
    }

    private let defaults: UserDefaults
    private let languageDomain: String?
    private let thermalStateProvider: () -> ProcessInfo.ThermalState
    private let powerSourceProvider: () -> PowerSourceState
    private let allowsMonitoring: Bool
    private let activityMonitor: AutomaticActivityMonitor
    private let findInstalledAgents: () -> Set<AgentProduct>
    private let looksForRunningAgents: Bool
    /// Agents seen running, which may be installed somewhere Ceylon doesn't look.
    private var runningAgents: Set<AgentProduct> = []
    private var lidWarningTask: Task<Void, Never>?
    private let assertions: PowerAsserting
    private let lidDisplay: ClosedLidDisplay
    private let helper: ClosedLidHelper
    private let agentInstaller: AgentIntegrationInstaller?
    private var timer: AnyCancellable?
    private var clockChanges: AnyCancellable?
    private var activation: AnyCancellable?
    private var wake: AnyCancellable?
    private var thermal: AnyCancellable?
    private var sleep: AnyCancellable?
    private var screens: AnyCancellable?
    private var customAgentRequests: AnyCancellable?
    private var powerSourceMonitor: PowerSourceMonitor?
    private var reconcileTask: Task<Void, Never>?
    private var revision = 0
    private var mayHaveLease = false
    private var hadConfirmedLease = false
    private var leaseError: String?
    private var displayError: String?
    private var processScanFailedAt: TimeInterval?
    private var pendingLidApproval = false
    private var expiryTask: Task<Void, Never>?
    private var lidMonitor: LidStateProviding?
    private var isLidClosed: Bool { lidMonitor?.isClosed == true }
    private var pendingSleep: Task<Void, Never>?
    private var handoffUntil: ContinuousClock.Instant?
    private var automaticExpiryTask: Task<Void, Never>?
    @Published private(set) var isShuttingDown = false
    private(set) var hasShutDown = false

    init(defaults: UserDefaults = .standard, languageDomain: String? = Bundle.main.bundleIdentifier, monitorAutomatically: Bool = true,
         helper: ClosedLidHelper? = nil, display: DisplayBrightness = BuiltInDisplayBrightness(),
         lid: LidStateProviding? = nil, assertions: PowerAsserting = PowerAssertions(),
         activityMonitor: AutomaticActivityMonitor? = nil,
         installedAgents: (() -> Set<AgentProduct>)? = nil,
         agentInstaller: AgentIntegrationInstaller? = AwakeModel.bundledAgentInstaller,
         thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
         powerSourceProvider: @escaping () -> PowerSourceState = { PowerSourceMonitor.currentState() }) {
        self.helper = helper ?? HelperClient()
        self.agentInstaller = agentInstaller
        self.assertions = assertions
        self.activityMonitor = activityMonitor ?? AutomaticActivityMonitor()
        self.defaults = defaults
        self.languageDomain = languageDomain
        language = Self.savedLanguage(defaults, domain: languageDomain)
        findInstalledAgents = installedAgents ?? Self.locateInstalledAgents
        looksForRunningAgents = installedAgents == nil
        self.thermalStateProvider = thermalStateProvider
        self.powerSourceProvider = powerSourceProvider
        lidDisplay = ClosedLidDisplay(display: display, defaults: defaults)
        // Reading the state before subscribing enables macOS thermal notifications.
        thermalState = thermalStateProvider()
        heatProtectionEnabled = defaults.bool(forKey: "heatProtectionEnabled")
        powerSource = powerSourceProvider()
        lowBatteryProtectionEnabled = defaults.bool(forKey: "lowBatteryProtectionEnabled")
        lowBatteryThreshold = LowBatteryThreshold(rawValue: defaults.integer(forKey: "lowBatteryThreshold")) ?? .twentyPercent
        powerAdapterOnly = defaults.bool(forKey: "powerAdapterOnly")
        endSessionOnSleep = defaults.bool(forKey: "endSessionOnSleep")
        showMenuBarCountdown = defaults.bool(forKey: "showMenuBarCountdown")
        countdownEndAction = defaults.string(forKey: "countdownEndAction").flatMap(CountdownEndAction.init(rawValue:)) ?? .sleep
        allowsMonitoring = monitorAutomatically
        let choices = Self.savedTimerChoices(defaults)
        let saved = SessionDuration(rawValue: defaults.integer(forKey: "duration")) ?? .indefinitely
        timerChoices = choices
        duration = saved.isTimed && !choices.contains(saved) ? choices[0] : saved
        keepDisplayOn = defaults.bool(forKey: "keepDisplayOn")
        automation = defaults.data(forKey: "automation").flatMap {
            try? JSONDecoder().decode(AutomationConfiguration.self, from: $0)
        } ?? AutomationConfiguration()
        closedLidEnabled = defaults.bool(forKey: "closedLidEnabled")
        if lidDisplay.hasPendingRestore {
            // A previous run ended while the lid was closed. Retried when the session state is next applied.
            Log.power.notice("Restoring built-in brightness left by a previous session.")
            try? lidDisplay.setDimmed(false)
        }
        refreshAgents()
        isPluginApproved = Self.pluginApproved(defaults: defaults, previouslyInstalled: !installedPluginTools.isEmpty)
        if isPluginApproved, allowsMonitoring, canInstallPlugin, !installedPluginTools.isEmpty {
            // An app update can carry a fix for the plugin, which agents load whether or not Ceylon is in use.
            do { try agentInstaller?.install(for: Set(installedPluginTools.map(\.product))) }
            catch { Log.automation.error("The agent plugin couldn't be updated: \(Log.english(error.localizedDescription), privacy: .public)") }
        }
        refreshServices()
        lidMonitor = lid ?? LidMonitor { [weak self] in
            guard let self else { return }
            if !isLidClosed { pendingSleep?.cancel() }
            updateDisplayState()
        }
        timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            self?.tick()
        }
        clockChanges = NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tick() }
        activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.refreshServices()
                self?.checkPlugin()
            }
        wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                self?.pendingSleep?.cancel()
                self?.tick()
            }
        thermal = NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePowerState() }
        powerSourceMonitor = PowerSourceMonitor { [weak self] in self?.updatePowerState() }
        sleep = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                self?.pendingSleep?.cancel()
                guard let self, endSessionOnSleep, isManuallyAwake else { return }
                setAwake(false)
            }
        screens = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.updateDisplayState() }
        self.helper.onConnectionLoss = { [weak self] in
            guard let self else { return }
            let wasConfirmed = confirmedLeaseUntil != nil
            confirmedLeaseUntil = nil
            if wasConfirmed {
                isLidWarningDelayed = false
                if isAwake && closedLidEnabled { reconcile() }
            }
        }
        self.activityMonitor.onUpdate = { [weak self] matches, scanError in
            self?.applyAutomaticScan(matches: matches, error: scanError)
        }
        self.activityMonitor.onScriptFailures = { [weak self] failures in
            guard let self, customAgentFailures != failures else { return }
            customAgentFailures = failures
        }
    }

    func applyAutomaticScan(matches: [AutomationMatch], error: Error?,
                            uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isShuttingDown, isAutoSession, activeRules.hasEnabledConditions else { return }
        if !hasCheckedAutomation { hasCheckedAutomation = true }
        var current = matches
        if let error {
            if processScanFailedAt == nil {
                processScanFailedAt = (error as? AutomaticActivityMonitor.ScanTimeout)?.startedAt ?? uptime
                Log.automation.error("Process monitoring failed: \(Log.english(error.localizedDescription), privacy: .public)")
            }
            // App and script observations are current. Give missing process observations five polling intervals to recover.
            if let processScanFailedAt, uptime - processScanFailedAt < AutomaticActivityMonitor.retryWindow {
                current += automaticMatches.filter { !$0.id.hasPrefix("app:") && !$0.id.hasPrefix(CustomAgentRule.matchPrefix) }
            }
        } else {
            processScanFailedAt = nil
        }
        if automaticMonitoringError != error?.localizedDescription { automaticMonitoringError = error?.localizedDescription }
        if !installedAgents.contains(.hermes), current.contains(where: { $0.id == AgentProduct.hermes.matchID }) {
            runningAgents.insert(.hermes)
            installedAgents.insert(.hermes)
        }
        if error == nil || !current.isEmpty { handoffUntil = nil }
        if current.map(\.id) != automaticMatches.map(\.id) {
            let summary = current.isEmpty ? "none" : current.map(\.logDescription).joined(separator: ", ")
            Log.automation.notice("Automatic matches: \(summary, privacy: .public)")
        }
        if automaticMatches != current { automaticMatches = current }
        updateAutomaticSession()
    }

    /// Choosing the running session's time again restarts its countdown. Auto and unlimited sessions have none.
    func selectDuration(_ selected: SessionDuration) {
        if selected != duration { duration = selected }
        else if isManuallyAwake, countdownEnd != nil { setAwake(true) }
    }

    func setAwake(_ enabled: Bool) {
        let wasAuto = isAutoSession
        // Keep an existing manual hold through Auto's first scan. A failed or stuck scan
        // may use the retry window, but never starts a release delay without a real match.
        if enabled && isManuallyAwake && isAwake && duration == .automatic {
            handoffUntil = ContinuousClock.now + .seconds(AutomaticActivityMonitor.retryWindow)
        }
        if let selected = enabled ? duration : session.duration {
            Log.power.notice("Session \(enabled ? "started" : "ended", privacy: .public): \(selected.logName, privacy: .public)")
        }
        let now = ContinuousClock.now
        session.setDuration(enabled ? duration : nil, now: now)
        deadline = session.displayedDeadline(at: now, wallTime: Date())
        scheduleExpiry()
        if wasAuto || isAutoSession {
            configureAutomation()
        } else {
            updatePowerState()
        }
    }

    private func updatePowerState(at now: ContinuousClock.Instant = .now) {
        let currentThermalState = thermalStateProvider()
        if thermalState != currentThermalState { thermalState = currentThermalState }
        let currentPowerSource = powerSourceProvider()
        if powerSource != currentPowerSource { powerSource = currentPowerSource }
        let previous = isAwake
        // A power notification can beat the countdown task to the main actor. Check
        // expiry against the same instant used below to avoid a gap at the deadline.
        if let countdownEnd, now >= countdownEnd { finishCountdown(); return }
        let handingOff = isAutoSession && handoffUntil.map { $0 > now } == true
        let desired = !isShuttingDown && pauseReason == nil && (session.isAwake(at: now) || handingOff)
        if desired {
            do {
                try assertions.preventIdleSystemSleep()
            } catch {
                try? lidDisplay.setDimmed(false)
                assertions.stop()
                isAwake = false
                errorMessage = error.localizedDescription
                reconcile()
                return
            }
        } else {
            do { try lidDisplay.setDimmed(false) }
            catch {
                // The built-in panel is offline while the lid is closed; restoration retries when it opens.
                if !isLidClosed { errorMessage = error.localizedDescription }
            }
            assertions.stop()
        }
        if isAwake != desired { isAwake = desired }
        if desired {
            updateDisplayState()
        }
        if previous != desired {
            if desired { delayLidWarning() }
            let change = desired ? "started" : "ended"
            let pause = pauseReason.map { String(describing: $0) } ?? "none"
            Log.power.info("Keep-awake \(change, privacy: .public); manual: \(self.isManuallyAwake), auto: \(self.isAutoSession), pause: \(pause, privacy: .public)")
            reconcile()
        }
    }

    private func delayLidWarning() {
        lidWarningTask?.cancel()
        isLidWarningDelayed = true
        lidWarningTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.lidWarningDelay) } catch { return }
            self?.isLidWarningDelayed = false
        }
    }

    private var displayPolicy: ClosedLidDisplayPolicy {
        ClosedLidDisplayPolicy(isAwake: isAwake, closedLidEnabled: closedLidEnabled,
                               isLidClosed: isLidClosed, keepDisplayOn: keepDisplayOn,
                               displays: lidDisplay.onlineDisplays)
    }

    private func updateDisplayState() {
        let policy = displayPolicy
        // A failed backlight restore must never strand the global display assertion.
        var failure: Error?
        func attempt(_ operation: () throws -> Void) {
            do { try operation() } catch { if failure == nil { failure = error } }
        }
        attempt { try assertions.updateUserActivity(keepActive: policy.shouldDim) }
        if !policy.shouldDim { attempt { try lidDisplay.setDimmed(false) } }
        attempt { try assertions.updateDisplay(keepOn: policy.keepDisplayOn) }
        if policy.shouldDim { attempt { try lidDisplay.setDimmed(true) } }
        if let failure {
            displayError = failure.localizedDescription
            if errorMessage != displayError { errorMessage = displayError }
        } else {
            if let displayError, errorMessage == displayError { errorMessage = nil }
            displayError = nil
        }
    }

    func addApplications(_ urls: [URL]) {
        for url in urls {
            guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else {
                errorMessage = String(localized: "Choose a macOS application with a valid app identifier.")
                continue
            }
            guard !automation.applications.contains(where: { $0.bundleIdentifier == identifier }) else { continue }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
                (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
            automation.applications.append(ApplicationRule(name: name, bundleIdentifier: identifier, path: url.path))
        }
    }

    @discardableResult
    func addCommand(_ input: String) -> Bool {
        guard let command = CommandRule.validated(input) else { return false }
        if !automation.commands.contains(where: { $0.command == command }) {
            automation.commands.append(CommandRule(command: command))
        }
        return true
    }

    @discardableResult
    func saveCustomAgent(_ draft: CustomAgentRule, original: CustomAgentRule? = nil) -> CustomAgentRule? {
        var rules = automation
        let conflict = rules.saveCustomAgent(draft, original: original)
        if rules != automation { automation = rules }
        return conflict
    }

    /// Saves agents added from the command line, now and whenever one arrives.
    func receiveCustomAgents() {
        receiveWaitingAgents()
        customAgentRequests = DistributedNotificationCenter.default().publisher(for: CustomAgentCommand.requestAdded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.receiveWaitingAgents() }
    }

    private func receiveWaitingAgents() {
        CustomAgentInbox().receive { requests in
            var rules = automation
            for request in requests where rules.setCustomAgent(name: request.name, script: request.script) {
                Log.automation.notice("Saved a custom agent from the command line: \(request.name, privacy: .public)")
            }
            if rules != automation { automation = rules }
        }
    }

    func removeCustomAgent(_ id: UUID) {
        automation.customAgents.removeAll { $0.id == id }
    }

    private func configureAutomation() {
        guard !isShuttingDown else { return }
        // Check consent before filtering the rules. A new agent can be the first to need an adapter.
        if isAutoSession, allowsMonitoring, isPluginApproved, automation.agentsEnabled, canInstallPlugin, let installer = agentInstaller {
            // Adds the plugin to newly installed agents and keeps the Cursor and Antigravity hooks pointed at this app.
            // A configuration folder left by an uninstalled agent doesn't get it.
            refreshAgents()
            let present = installedAgents.union(installedPluginTools.map(\.product))
            do { try installer.install(for: present) }
            catch { errorMessage = error.localizedDescription }
            refreshAgents()
        }
        let rules = activeRules
        let shouldMonitor = isAutoSession && rules.hasEnabledConditions
        if !shouldMonitor {
            handoffUntil = nil
            automaticMatches = []
            processScanFailedAt = nil
            hasCheckedAutomation = false
            automaticMonitoringError = nil
        } else {
            let agentIDs = rules.enabledAgents.map(\.matchID) + rules.enabledCustomAgents.map(\.matchID)
            let appIDs = rules.appsEnabled ? rules.applications.filter(\.isEnabled).map { "app:\($0.id)" } : []
            let commandIDs = rules.commandsEnabled ? rules.commands.filter(\.isEnabled).map { "command:\($0.id)" } : []
            let enabledIDs = Set(agentIDs + appIDs + commandIDs)
            automaticMatches.removeAll { !enabledIDs.contains($0.id) }
        }
        updateAutomaticSession()
        if allowsMonitoring { activityMonitor.update(configuration: shouldMonitor ? rules : nil) }
    }

    // Versions before the consent prompt installed the plugin automatically.
    nonisolated static func pluginApproved(defaults: UserDefaults, previouslyInstalled: @autoclosure () -> Bool) -> Bool {
        defaults.object(forKey: "agentAdaptersApproved") as? Bool ?? previouslyInstalled()
    }

    nonisolated static var bundledAgentInstaller: AgentIntegrationInstaller? {
        guard Bundle.main.bundleIdentifier == HelperIdentity.app,
              let resources = Bundle.main.resourceURL, let executable = Bundle.main.executableURL else { return nil }
        return AgentIntegrationInstaller(home: FileManager.default.homeDirectoryForCurrentUser,
                                         resources: resources.appendingPathComponent("AgentIntegrations"),
                                         executable: executable, environment: ProcessInfo.processInfo.environment)
    }

    nonisolated static func locateInstalledAgents() -> Set<AgentProduct> {
        AgentInstallation(home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment,
                          applicationURLs: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }).installedProducts
    }

    /// Also finds agents running from an unusual location.
    func refreshRunningAgents() async {
        guard looksForRunningAgents else { return }
        let lookForHermes = !installedAgents.contains(.hermes)
        let running = await Task.detached(priority: .userInitiated) {
            var products = Set(((try? ProcessSnapshot.capture(includingLaunchPaths: false)) ?? []).compactMap { $0.codingAgent?.product })
            if lookForHermes, HermesGateway().isRunning { products.insert(.hermes) }
            return products
        }.value
        runningAgents.formUnion(running)
        checkPlugin()
    }

    /// Also applies a plugin that was added or removed outside Ceylon.
    func checkPlugin() {
        let wasInstalled = isPluginInstalled
        refreshAgents()
        if isPluginInstalled != wasInstalled { configureAutomation() }
    }

    func refreshAgents() {
        let installed = findInstalledAgents().union(runningAgents)
        if installedAgents != installed { installedAgents = installed }
        guard let installer = agentInstaller else { return }
        availablePluginTools = installer.availableTools
        installedPluginTools = installer.installedTools
        hasPluginRemnants = !installedPluginTools.isEmpty || installer.hasPluginRemnants
        openClawPolicyBlocked = installedPluginTools.contains(.openClaw) && installer.openClawPolicyBlocked
    }

    func installPlugin() {
        guard canInstallPlugin else {
            errorMessage = String(localized: "Move Ceylon to Applications and reopen it before installing the agent plugin.")
            return
        }
        isPluginApproved = true
        defaults.set(true, forKey: "agentAdaptersApproved")
        if let installer = agentInstaller {
            do {
                try installer.install(for: Set(pluginTools.map(\.product)))
                Log.automation.notice("Installed the agent plugin.")
            } catch { errorMessage = error.localizedDescription }
        }
        refreshAgents()
        configureAutomation()
    }

    func removePlugin() {
        isPluginApproved = false
        defaults.set(false, forKey: "agentAdaptersApproved")
        if let pluginRemovalError, errorMessage == pluginRemovalError { errorMessage = nil }
        pluginRemovalError = nil
        if let installer = agentInstaller {
            do {
                try installer.uninstall()
                Log.automation.notice("Removed the agent plugin.")
            } catch {
                pluginRemovalError = error.localizedDescription
                errorMessage = pluginRemovalError
            }
        }
        refreshAgents()
        configureAutomation()
    }

    /// Ends sessions and removes the helper, agent plugin, and login item so the app can be trashed.
    func removeSystemComponents() async -> Bool {
        let previousError = errorMessage
        errorMessage = nil
        setAwake(false)
        setClosedLid(false)
        await reconcileTask?.value
        do { try await helper.unregister() }
        catch { errorMessage = error.localizedDescription }
        removePlugin()
        if launchAtLogin { setLaunchAtLogin(false) }
        refreshServices()
        let succeeded = errorMessage == nil
        if succeeded { errorMessage = previousError }
        return succeeded
    }

    private func updateAutomaticSession() {
        var updated = session
        updated.updateAutomatic(hasMatch: !automaticMatches.isEmpty,
                                enabled: activeRules.hasEnabledConditions,
                                grace: automation.gracePeriod, now: .now)
        if session != updated { session = updated }
        scheduleAutomaticExpiry()
        updatePowerState()
    }

    private func scheduleAutomaticExpiry() {
        automaticExpiryTask?.cancel()
        guard let expiry = handoffUntil ?? session.automaticDeadline, expiry > .now else { return }
        automaticExpiryTask = Task { [weak self] in
            do {
                try await Task.sleep(until: expiry, clock: .continuous)
                try Task.checkCancellation()
                self?.handoffUntil = nil
                self?.updatePowerState()
            } catch { /* New matches or a settings change cancel the grace period. */ }
        }
    }

    func setClosedLid(_ enabled: Bool) {
        pendingLidApproval = false
        if enabled {
            var registrationError: Error?
            do { try helper.register() }
            catch { registrationError = error }
            // Registration can throw even though the request is now waiting for approval.
            helperStatus = helper.status
            switch helperStatus {
            case .enabled: break
            case .requiresApproval:
                pendingLidApproval = true
                helper.openApprovalSettings()
                return
            default:
                errorMessage = registrationError?.localizedDescription ?? String(localized: "Ceylon couldn’t register the closed-lid helper. Move Ceylon to Applications and try again.")
                return
            }
        }
        // Closed-lid sessions can run in a bag; pause them if the Mac overheats. Users can still turn this off.
        if enabled && !closedLidEnabled && !heatProtectionEnabled { heatProtectionEnabled = true }
        if enabled && !closedLidEnabled { delayLidWarning() }
        closedLidEnabled = enabled
        defaults.set(enabled, forKey: "closedLidEnabled")
        updateDisplayState()
        reconcile()
    }

    func openHelperApproval() {
        if closedLidEnabled || pendingLidApproval { setClosedLid(true) }
        else { helper.openApprovalSettings() }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refreshServices()
        } catch { errorMessage = error.localizedDescription }
    }

    func openLockSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    func shutdown() async {
        guard !isShuttingDown else {
            await reconcileTask?.value
            await pendingSleep?.value
            return
        }
        isShuttingDown = true
        activityMonitor.stop()
        timer = nil
        clockChanges = nil
        thermal = nil
        sleep = nil
        screens = nil
        powerSourceMonitor = nil
        expiryTask?.cancel()
        automaticExpiryTask?.cancel()
        session.clear()
        handoffUntil = nil
        deadline = nil
        automaticMatches = []
        updatePowerState()
        await reconcileTask?.value
        helper.disconnect()
        await pendingSleep?.value
        hasShutDown = true
    }

    func refreshServices() {
        let saved = savedLanguage
        if language != saved { language = saved } // Changed in System Settings.
        // Assigning an unchanged value would still redraw the menu bar item.
        let status = helper.status, login = SMAppService.mainApp.status == .enabled
        if helperStatus != status { helperStatus = status }
        if launchAtLogin != login { launchAtLogin = login }
        if pendingLidApproval, helperStatus != .requiresApproval {
            pendingLidApproval = false
            if helperStatus == .enabled { setClosedLid(true) }
        }
    }

    func tick(at now: ContinuousClock.Instant = .now, wallTime: Date = Date()) {
        if let countdownEnd, now >= countdownEnd { finishCountdown() }
        else {
            // Resynchronize after clock changes, including changes while asleep.
            if let deadline, let adjusted = session.displayedDeadline(at: now, wallTime: wallTime),
               abs(adjusted.timeIntervalSince(deadline)) > 0.1 { self.deadline = adjusted }
            if let confirmedLeaseUntil, confirmedLeaseUntil <= ProcessInfo.processInfo.systemUptime { self.confirmedLeaseUntil = nil }
            updatePowerState(at: now)
            if isAwake { reconcile() }
        }
        refreshServices()
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let countdownEnd, isManuallyAwake else { return }
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(until: countdownEnd, clock: .continuous)
                try Task.checkCancellation()
                self?.finishCountdown()
            } catch { /* A changed duration or stopped session cancels expiry. */ }
        }
    }

    private func finishCountdown() {
        guard isManuallyAwake, countdownEnd != nil else { return }
        switch countdownEndAction {
        case .sleep:
            setAwake(false)
        case .setToAuto:
            Log.power.notice("Countdown ended; switching to Auto Mode.")
            // Selecting Auto restarts the active session as Auto Mode, as choosing it in the menu does.
            duration = .automatic
        }
    }

    private func reconcile() {
        if isAwake && closedLidEnabled { pendingSleep?.cancel() }
        else if confirmedLeaseUntil != nil { confirmedLeaseUntil = nil }
        revision += 1
        guard reconcileTask == nil else { return }
        reconcileTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                let observedRevision = revision
                let desired = isAwake && closedLidEnabled
                do {
                    if desired {
                        mayHaveLease = true
                        let requestedAt = ProcessInfo.processInfo.systemUptime
                        try await helper.renew()
                        hadConfirmedLease = true
                        if isAwake && closedLidEnabled {
                            confirmedLeaseUntil = requestedAt + HelperIdentity.leaseDuration
                        }
                    } else if mayHaveLease {
                        let released = try await helper.end()
                        mayHaveLease = false
                        // Let the helper exit while idle; it restarts on demand.
                        helper.disconnect()
                        // The helper may have applied the first renewal even if its reply was lost.
                        if released || hadConfirmedLease { sleepIfLidClosed() }
                        hadConfirmedLease = false
                    }
                    if let leaseError, errorMessage == leaseError { errorMessage = nil }
                    leaseError = nil
                } catch {
                    confirmedLeaseUntil = nil
                    isLidWarningDelayed = false
                    leaseError = error.localizedDescription
                    errorMessage = leaseError
                    if !desired {
                        helper.disconnect() // Disconnection also restores an outstanding lease.
                        mayHaveLease = false
                        if hadConfirmedLease { sleepIfLidClosed() }
                        hadConfirmedLease = false
                    }
                    // A renewal may have reached the helper before a timeout. Keep its connection
                    // and retry on the next tick while the user still wants closed-lid protection.
                }
                if observedRevision == revision { break }
            } while true
            reconcileTask = nil
        }
    }

    /// A dock can briefly lose both video and power. Require two seconds of consistent
    /// readings after release, without delaying another renewal or trusting cached lid events.
    private func sleepIfLidClosed() {
        pendingSleep?.cancel()
        guard !(isAwake && closedLidEnabled), let lidMonitor else { return }
        let displays = lidDisplay.onlineDisplays
        let power = powerSourceProvider().source
        guard ClosedLidDisplayPolicy.shouldSleepWhenHoldEnds(
            isLidClosed: lidMonitor.isClosed, closingCausesSleep: lidMonitor.closingCausesSleep,
            displays: displays, power: power
        ) else { return }
        pendingSleep = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<8 {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard !Task.isCancelled, !(isAwake && closedLidEnabled),
                      lidMonitor.isClosed, lidMonitor.closingCausesSleep,
                      lidDisplay.onlineDisplays == displays, powerSourceProvider().source == power else { return }
            }
            Log.power.notice("Closed-lid keep-awake ended with the lid shut; putting the Mac to sleep.")
            do { try assertions.sleepSystem() }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
