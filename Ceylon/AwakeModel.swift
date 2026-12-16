import AppKit
import Combine
import ServiceManagement

@MainActor
final class AwakeModel: ObservableObject {
    @Published private(set) var isAwake = false
    @Published private(set) var deadline: Date?
    @Published var errorMessage: String? {
        didSet { if let errorMessage { Log.app.error("\(errorMessage, privacy: .public)") } }
    }
    @Published private(set) var closedLidEnabled = false
    @Published private var confirmedLeaseUntil: TimeInterval?
    var waitingForLidProtection: Bool {
        isAwake && closedLidEnabled && (confirmedLeaseUntil ?? 0) <= ProcessInfo.processInfo.systemUptime
    }
    @Published private(set) var helperStatus = SMAppService.Status.notRegistered
    @Published private(set) var launchAtLogin = false
    @Published private(set) var automaticMatches: [AutomationMatch] = []
    @Published private(set) var automaticMonitoringError: String?
    @Published private(set) var thermalState: ProcessInfo.ThermalState
    @Published private(set) var powerSource: PowerSourceState
    /// Agents with a configuration folder, which can use an activity adapter.
    @Published private(set) var adapterTools: [AgentIntegrationInstaller.Tool] = []
    @Published private(set) var installedAdapters: [AgentIntegrationInstaller.Tool] = []
    /// Adapters change other apps' configuration, so they're installed only after the user agrees.
    @Published private(set) var agentAdaptersApproved = false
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
    var automationStatus: String {
        if !isAutoSession { return "Off" }
        if !automation.hasEnabledConditions { return "No conditions enabled" }
        if let pauseReason { return pauseReason.automationStatus }
        if automaticMonitoringError != nil { return "Process monitoring unavailable" }
        if !hasCheckedAutomation { return "Checking…" }
        if !automaticMatches.isEmpty { return isAwake ? "Keeping awake" : "Unable to keep awake" }
        if session.isAutomatic(at: Date()) { return "Waiting to allow sleep" }
        return "Waiting for a match"
    }

    @Published var duration: SessionDuration {
        didSet {
            defaults.set(duration.rawValue, forKey: "duration")
            if hasActiveSession && duration != session.duration { setAwake(true) }
        }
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
    @Published var countdownEndAction: CountdownEndAction {
        didSet { defaults.set(countdownEndAction.rawValue, forKey: "countdownEndAction") }
    }

    private let defaults: UserDefaults
    private let thermalStateProvider: () -> ProcessInfo.ThermalState
    private let powerSourceProvider: () -> PowerSourceState
    private let allowsMonitoring: Bool
    private let activityMonitor = AutomaticActivityMonitor()
    private let assertions = PowerAssertions()
    private let lidDisplay: ClosedLidDisplay
    private let helper: ClosedLidHelper
    private var timer: AnyCancellable?
    private var activation: AnyCancellable?
    private var wake: AnyCancellable?
    private var thermal: AnyCancellable?
    private var sleep: AnyCancellable?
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
    private var lidMonitor: LidMonitor?
    private var isLidClosed = false
    private var automaticExpiryTask: Task<Void, Never>?
    private var isShuttingDown = false
    private(set) var hasShutDown = false

    init(defaults: UserDefaults = .standard, monitorAutomatically: Bool = true,
         helper: ClosedLidHelper? = nil, display: DisplayBrightness = BuiltInDisplayBrightness(),
         thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
         powerSourceProvider: @escaping () -> PowerSourceState = { PowerSourceMonitor.currentState() }) {
        self.helper = helper ?? HelperClient()
        self.defaults = defaults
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
        duration = SessionDuration(rawValue: defaults.integer(forKey: "duration")) ?? .indefinitely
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
        refreshAgentAdapters()
        if let approved = defaults.object(forKey: "agentAdaptersApproved") as? Bool {
            agentAdaptersApproved = approved
        } else {
            // Earlier versions installed adapters automatically; keep existing installations working.
            agentAdaptersApproved = !installedAdapters.isEmpty
        }
        refreshServices()
        lidMonitor = LidMonitor { [weak self] closed in
            guard let self else { return }
            isLidClosed = closed
            updateDisplayState()
        }
        timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            self?.tick()
        }
        activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshServices() }
        wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.tick() }
        thermal = NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePowerState() }
        powerSourceMonitor = PowerSourceMonitor { [weak self] in self?.updatePowerState() }
        sleep = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                guard let self, endSessionOnSleep, isManuallyAwake else { return }
                setAwake(false)
            }
        self.helper.onConnectionLoss = { [weak self] in
            guard let self else { return }
            let wasConfirmed = confirmedLeaseUntil != nil
            confirmedLeaseUntil = nil
            if wasConfirmed && isAwake && closedLidEnabled { reconcile() }
        }
        activityMonitor.onUpdate = { [weak self] matches, scanError in
            self?.applyAutomaticScan(matches: matches, error: scanError)
        }
    }

    func applyAutomaticScan(matches: [AutomationMatch], error: Error?,
                            uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isShuttingDown, isAutoSession, automation.hasEnabledConditions else { return }
        hasCheckedAutomation = true
        var current = matches
        if let error {
            if processScanFailedAt == nil {
                processScanFailedAt = uptime
                Log.automation.error("Process monitoring failed: \(error.localizedDescription, privacy: .public)")
            }
            // App observations are current. Give missing process observations five polling intervals to recover.
            if let processScanFailedAt, uptime - processScanFailedAt < 10 {
                current += automaticMatches.filter { !$0.id.hasPrefix("app:") }
            }
        } else {
            processScanFailedAt = nil
        }
        automaticMonitoringError = error?.localizedDescription
        if current.map(\.id) != automaticMatches.map(\.id) {
            let summary = current.isEmpty ? "none" : current.map(\.logDescription).joined(separator: ", ")
            Log.automation.notice("Automatic matches: \(summary, privacy: .public)")
        }
        automaticMatches = current
        updateAutomaticSession(completedScan: true)
    }

    func setAwake(_ enabled: Bool) {
        let wasAuto = isAutoSession
        if let selected = enabled ? duration : session.duration {
            Log.power.notice("Session \(enabled ? "started" : "ended", privacy: .public): \(selected.title, privacy: .public)")
        }
        session.setDuration(enabled ? duration : nil, now: Date())
        deadline = session.manualDeadline
        scheduleExpiry()
        if wasAuto || isAutoSession {
            configureAutomation()
        } else {
            updatePowerState()
        }
    }

    private func updatePowerState() {
        let currentThermalState = thermalStateProvider()
        if thermalState != currentThermalState { thermalState = currentThermalState }
        let currentPowerSource = powerSourceProvider()
        if powerSource != currentPowerSource { powerSource = currentPowerSource }
        let previous = isAwake
        let now = Date()
        if !isShuttingDown, let deadline, now >= deadline {
            finishCountdown(at: now)
            return
        }
        let desired = !isShuttingDown && pauseReason == nil && session.isAwake(at: now)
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
        isAwake = desired
        if desired {
            updateDisplayState()
        }
        if previous != desired {
            let change = desired ? "started" : "ended"
            let pause = pauseReason.map { String(describing: $0) } ?? "none"
            Log.power.info("Keep-awake \(change, privacy: .public); manual: \(self.isManuallyAwake), auto: \(self.isAutoSession), pause: \(pause, privacy: .public)")
            reconcile()
        }
    }

    private func updateDisplayState() {
        let policy = ClosedLidDisplayPolicy(isAwake: isAwake, closedLidEnabled: closedLidEnabled,
                                            isLidClosed: isLidClosed, keepDisplayOn: keepDisplayOn)
        do {
            try assertions.updateUserActivity(keepActive: policy.shouldDim)
            if policy.shouldDim {
                try assertions.updateDisplay(keepOn: true)
                try lidDisplay.setDimmed(true)
            } else {
                // Restore the backlight before allowing the display to sleep again.
                try lidDisplay.setDimmed(false)
                try assertions.updateDisplay(keepOn: policy.keepDisplayOn)
            }
            if let displayError, errorMessage == displayError { errorMessage = nil }
            displayError = nil
        } catch {
            displayError = error.localizedDescription
            if errorMessage != displayError { errorMessage = displayError }
        }
    }

    func addApplications(_ urls: [URL]) {
        for url in urls {
            guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else {
                errorMessage = "Choose a macOS application with a valid app identifier."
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

    private func configureAutomation() {
        guard !isShuttingDown else { return }
        let shouldMonitor = isAutoSession && automation.hasEnabledConditions
        if shouldMonitor && allowsMonitoring && automation.agentsEnabled && agentAdaptersApproved, let installer = agentInstaller {
            // Refreshes adapters for newly installed agents and keeps Cursor's hook pointed at this app.
            do { try installer.install() }
            catch { errorMessage = error.localizedDescription }
            refreshAgentAdapters()
        }
        if !shouldMonitor {
            automaticMatches = []
            processScanFailedAt = nil
            hasCheckedAutomation = false
            automaticMonitoringError = nil
        } else {
            let agentIDs = automation.agentsEnabled ? CodingAgent.allCases.map(\.matchID) : []
            let appIDs = automation.appsEnabled ? automation.applications.filter(\.isEnabled).map { "app:\($0.id)" } : []
            let commandIDs = automation.commandsEnabled ? automation.commands.filter(\.isEnabled).map { "command:\($0.id)" } : []
            let enabledIDs = Set(agentIDs + appIDs + commandIDs)
            automaticMatches.removeAll { !enabledIDs.contains($0.id) }
        }
        updateAutomaticSession()
        if allowsMonitoring { activityMonitor.update(configuration: shouldMonitor ? automation : nil) }
    }

    private var agentInstaller: AgentIntegrationInstaller? {
        guard Bundle.main.bundleIdentifier == HelperIdentity.app,
              let resources = Bundle.main.resourceURL, let executable = Bundle.main.executableURL else { return nil }
        return AgentIntegrationInstaller(home: FileManager.default.homeDirectoryForCurrentUser,
                                         resources: resources.appendingPathComponent("AgentIntegrations"),
                                         executable: executable, environment: ProcessInfo.processInfo.environment)
    }

    func refreshAgentAdapters() {
        guard let installer = agentInstaller else { return }
        adapterTools = installer.availableTools
        installedAdapters = installer.installedTools
    }

    func installAgentAdapters() {
        guard let installer = agentInstaller else { return }
        agentAdaptersApproved = true
        defaults.set(true, forKey: "agentAdaptersApproved")
        do {
            try installer.install()
            Log.automation.notice("Installed agent adapters.")
        } catch { errorMessage = error.localizedDescription }
        refreshAgentAdapters()
    }

    func removeAgentAdapters() {
        agentAdaptersApproved = false
        defaults.set(false, forKey: "agentAdaptersApproved")
        guard let installer = agentInstaller else { return }
        do {
            try installer.uninstall()
            Log.automation.notice("Removed agent adapters.")
        } catch { errorMessage = error.localizedDescription }
        refreshAgentAdapters()
    }

    /// Ends sessions and removes the helper, agent adapters, and login item so the app can be trashed.
    func removeSystemComponents() async -> Bool {
        let previousError = errorMessage
        errorMessage = nil
        setAwake(false)
        setClosedLid(false)
        await reconcileTask?.value
        do { try await helper.unregister() }
        catch { errorMessage = error.localizedDescription }
        removeAgentAdapters()
        if launchAtLogin { setLaunchAtLogin(false) }
        refreshServices()
        let succeeded = errorMessage == nil
        if succeeded { errorMessage = previousError }
        return succeeded
    }

    private func updateAutomaticSession(completedScan: Bool = false) {
        session.updateAutomatic(hasMatch: !automaticMatches.isEmpty,
                                enabled: automation.hasEnabledConditions,
                                grace: automation.gracePeriod, now: Date(), completedScan: completedScan)
        scheduleAutomaticExpiry()
        updatePowerState()
    }

    private func scheduleAutomaticExpiry() {
        automaticExpiryTask?.cancel()
        guard let expiry = [session.automaticDeadline, session.automaticHandoffDeadline].compactMap({ $0 }).min(),
              expiry > Date() else { return }
        automaticExpiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                try Task.checkCancellation()
                self?.updateAutomaticSession()
            } catch { /* New matches or a settings change cancel the grace period. */ }
        }
    }

    func setClosedLid(_ enabled: Bool) {
        if enabled {
            do {
                try helper.register()
                helperStatus = helper.status
                guard helperStatus == .enabled else {
                    pendingLidApproval = true
                    return
                }
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        pendingLidApproval = false
        // Closed-lid sessions can run in a bag; pause them if the Mac overheats. Users can still turn this off.
        if enabled && !closedLidEnabled && !heatProtectionEnabled { heatProtectionEnabled = true }
        closedLidEnabled = enabled
        defaults.set(enabled, forKey: "closedLidEnabled")
        updateDisplayState()
        reconcile()
    }

    func openHelperApproval() { SMAppService.openSystemSettingsLoginItems() }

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

    func turnDisplayOff() {
        do {
            if isAwake && closedLidEnabled && isLidClosed {
                updateDisplayState()
                return
            }
            keepDisplayOn = false
            try sleepDisplays()
        } catch { errorMessage = error.localizedDescription }
    }

    private func sleepDisplays() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            guard process.terminationStatus != 0 else { return }
            Task { @MainActor in
                self?.errorMessage = "macOS couldn’t turn the display off. Try again."
            }
        }
        try process.run()
    }

    func shutdown() async {
        guard !isShuttingDown else {
            await reconcileTask?.value
            return
        }
        isShuttingDown = true
        activityMonitor.stop()
        timer = nil
        thermal = nil
        sleep = nil
        powerSourceMonitor = nil
        expiryTask?.cancel()
        automaticExpiryTask?.cancel()
        session.clear()
        deadline = nil
        automaticMatches = []
        updatePowerState()
        await reconcileTask?.value
        helper.disconnect()
        hasShutDown = true
    }

    func refreshServices() {
        helperStatus = helper.status
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if pendingLidApproval, helperStatus == .enabled { setClosedLid(true) }
    }

    private func tick() {
        updatePowerState()
        if isAwake { reconcile() }
        refreshServices()
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let deadline, isManuallyAwake else { return }
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                try Task.checkCancellation()
                self?.updatePowerState()
            } catch { /* A changed duration or stopped session cancels expiry. */ }
        }
    }

    /// Move to Auto before re-evaluating power, so an asynchronous scan cannot interrupt the hold.
    func finishCountdown(at now: Date) {
        let waitForScan = allowsMonitoring && isAwake && pauseReason == nil && automation.hasEnabledConditions
        guard session.finishCountdown(action: countdownEndAction, now: now, waitForScan: waitForScan) else { return }
        deadline = nil
        scheduleExpiry()
        if isAutoSession {
            duration = .automatic
            Log.power.notice("Countdown ended; switching to Auto.")
            configureAutomation()
        } else {
            Log.power.notice("Countdown ended.")
            updatePowerState()
        }
    }

    private func reconcile() {
        if !(isAwake && closedLidEnabled) { confirmedLeaseUntil = nil }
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
                        try await helper.end()
                        mayHaveLease = false
                        // Let the helper exit while idle; it restarts on demand.
                        helper.disconnect()
                        if hadConfirmedLease { sleepIfLidClosed() }
                        hadConfirmedLease = false
                    }
                    if let leaseError, errorMessage == leaseError { errorMessage = nil }
                    leaseError = nil
                } catch {
                    confirmedLeaseUntil = nil
                    leaseError = error.localizedDescription
                    errorMessage = leaseError
                    if !desired {
                        helper.disconnect() // Disconnection also restores an outstanding lease.
                        mayHaveLease = false
                        if hadConfirmedLease {
                            try? await Task.sleep(for: .seconds(1))
                            sleepIfLidClosed()
                        }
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

    /// macOS sleeps when the lid closes, but not again when a closed-lid hold ends with the lid already shut.
    /// The display Ceylon kept awake would then stay on, and with display sleep set to Never the Mac would
    /// stay awake and unlocked indefinitely. Finish what closing the lid started.
    private func sleepIfLidClosed() {
        guard !isShuttingDown, !(isAwake && closedLidEnabled),
              let lidMonitor, lidMonitor.isClosed, lidMonitor.closingCausesSleep else { return }
        Log.power.notice("Closed-lid keep-awake ended with the lid shut; putting the Mac to sleep.")
        do { try PowerAssertions.sleepSystem() }
        catch { errorMessage = error.localizedDescription }
    }
}
