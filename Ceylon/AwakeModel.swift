import AppKit
import Combine
import ServiceManagement

@MainActor
final class AwakeModel: ObservableObject {
    @Published private(set) var isAwake = false
    @Published private(set) var deadline: Date?
    @Published var errorMessage: String?
    @Published private(set) var closedLidEnabled = false
    @Published private(set) var helperStatus = SMAppService.Status.notRegistered
    @Published private(set) var launchAtLogin = false
    @Published private(set) var automaticMatches: [AutomationMatch] = []
    @Published private(set) var automaticMonitoringError: String?
    @Published private(set) var thermalState: ProcessInfo.ThermalState
    @Published private(set) var powerSource: PowerSourceState
    @Published private var session = KeepAwakeSession()
    @Published private var hasCheckedAutomation = false

    @Published var automation: AutomationConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(automation) { defaults.set(data, forKey: "automation") }
            configureAutomation()
        }
    }

    var isManuallyAwake: Bool { session.isManual }
    var isAutomaticallyAwake: Bool { session.isAutomatic(at: Date()) }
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
        if !automation.isEnabled { return "Off" }
        if !automation.hasEnabledConditions { return "No conditions enabled" }
        if let pauseReason { return pauseReason.automationStatus }
        if automaticMonitoringError != nil { return "Monitoring unavailable" }
        if !hasCheckedAutomation { return "Checking…" }
        if !automaticMatches.isEmpty { return isAwake ? "Keeping awake" : "Unable to keep awake" }
        if isAutomaticallyAwake { return "Waiting to allow sleep" }
        return "Watching for a match"
    }

    @Published var duration: SessionDuration {
        didSet {
            defaults.set(duration.rawValue, forKey: "duration")
            if isManuallyAwake { setAwake(true) }
        }
    }
    @Published var keepDisplayOn: Bool {
        didSet {
            defaults.set(keepDisplayOn, forKey: "keepDisplayOn")
            if isAwake {
                do { try updateDisplayState() }
                catch { errorMessage = error.localizedDescription }
            }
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

    private let defaults: UserDefaults
    private let thermalStateProvider: () -> ProcessInfo.ThermalState
    private let powerSourceProvider: () -> PowerSourceState
    private let allowsMonitoring: Bool
    private let activityMonitor = AutomaticActivityMonitor()
    private let assertions = PowerAssertions()
    private let lidDisplay = ClosedLidDisplay(display: BuiltInDisplayBrightness())
    private let helper = HelperClient()
    private var timer: AnyCancellable?
    private var activation: AnyCancellable?
    private var wake: AnyCancellable?
    private var thermal: AnyCancellable?
    private var sleep: AnyCancellable?
    private var powerSourceMonitor: PowerSourceMonitor?
    private var reconcileTask: Task<Void, Never>?
    private var revision = 0
    private var mayHaveLease = false
    private var pendingLidApproval = false
    private var expiryTask: Task<Void, Never>?
    private var lidMonitor: LidMonitor?
    private var isLidClosed = false
    private var automaticExpiryTask: Task<Void, Never>?
    private var isShuttingDown = false

    init(defaults: UserDefaults = .standard, monitorAutomatically: Bool = true,
         thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
         powerSourceProvider: @escaping () -> PowerSourceState = { PowerSourceMonitor.currentState() }) {
        self.defaults = defaults
        self.thermalStateProvider = thermalStateProvider
        self.powerSourceProvider = powerSourceProvider
        // Reading the state before subscribing enables macOS thermal notifications.
        thermalState = thermalStateProvider()
        heatProtectionEnabled = defaults.bool(forKey: "heatProtectionEnabled")
        powerSource = powerSourceProvider()
        lowBatteryProtectionEnabled = defaults.bool(forKey: "lowBatteryProtectionEnabled")
        lowBatteryThreshold = LowBatteryThreshold(rawValue: defaults.integer(forKey: "lowBatteryThreshold")) ?? .twentyPercent
        powerAdapterOnly = defaults.bool(forKey: "powerAdapterOnly")
        endSessionOnSleep = defaults.bool(forKey: "endSessionOnSleep")
        showMenuBarCountdown = defaults.bool(forKey: "showMenuBarCountdown")
        allowsMonitoring = monitorAutomatically
        duration = SessionDuration(rawValue: defaults.integer(forKey: "duration")) ?? .indefinitely
        keepDisplayOn = defaults.bool(forKey: "keepDisplayOn")
        automation = defaults.data(forKey: "automation").flatMap {
            try? JSONDecoder().decode(AutomationConfiguration.self, from: $0)
        } ?? AutomationConfiguration()
        closedLidEnabled = defaults.bool(forKey: "closedLidEnabled")
        refreshServices()
        lidMonitor = LidMonitor { [weak self] closed in
            guard let self else { return }
            isLidClosed = closed
            do { try updateDisplayState() }
            catch { errorMessage = error.localizedDescription }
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
        activityMonitor.onUpdate = { [weak self] result in
            guard let self, !isShuttingDown else { return }
            hasCheckedAutomation = true
            switch result {
            case .success(let matches):
                automaticMonitoringError = nil
                automaticMatches = matches
                updateAutomaticSession()
            case .failure(let error):
                automaticMonitoringError = error.localizedDescription
                automaticMatches = []
                session.updateAutomatic(hasMatch: false, enabled: false, grace: .immediately, now: Date())
                scheduleAutomaticExpiry()
                updatePowerState()
            }
        }
        configureAutomation()
    }

    func setAwake(_ enabled: Bool) {
        session.setManual(enabled, duration: duration, now: Date())
        deadline = session.manualDeadline
        scheduleExpiry()
        updatePowerState()
    }

    private func updatePowerState() {
        let currentThermalState = thermalStateProvider()
        if thermalState != currentThermalState { thermalState = currentThermalState }
        let currentPowerSource = powerSourceProvider()
        if powerSource != currentPowerSource { powerSource = currentPowerSource }
        let previous = isAwake
        let desired = !isShuttingDown && pauseReason == nil && session.isAwake(at: Date())
        if desired {
            do {
                let policy = ClosedLidDisplayPolicy(isAwake: desired, closedLidEnabled: closedLidEnabled,
                                                    isLidClosed: isLidClosed, keepDisplayOn: keepDisplayOn)
                try assertions.start(keepDisplayOn: policy.keepDisplayOn, keepUserActive: policy.shouldDim)
                try lidDisplay.setDimmed(policy.shouldDim)
            }
            catch {
                try? lidDisplay.setDimmed(false)
                assertions.stop()
                isAwake = false
                errorMessage = error.localizedDescription
                reconcile()
                return
            }
        } else {
            do { try lidDisplay.setDimmed(false) }
            catch { errorMessage = error.localizedDescription }
            assertions.stop()
        }
        isAwake = desired
        if previous != desired { reconcile() }
    }

    private func updateDisplayState() throws {
        let policy = ClosedLidDisplayPolicy(isAwake: isAwake, closedLidEnabled: closedLidEnabled,
                                            isLidClosed: isLidClosed, keepDisplayOn: keepDisplayOn)
        try assertions.updateUserActivity(keepActive: policy.shouldDim)
        if policy.shouldDim {
            try assertions.updateDisplay(keepOn: true)
            try lidDisplay.setDimmed(true)
        } else {
            // Restore the backlight before allowing the display to sleep again.
            try lidDisplay.setDimmed(false)
            try assertions.updateDisplay(keepOn: policy.keepDisplayOn)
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
        guard allowsMonitoring, !isShuttingDown else { return }
        if automation.isEnabled && automation.agentsEnabled,
           Bundle.main.bundleIdentifier == HelperIdentity.app,
           let resources = Bundle.main.resourceURL, let executable = Bundle.main.executableURL {
            do {
                try AgentIntegrationInstaller(home: FileManager.default.homeDirectoryForCurrentUser,
                    resources: resources.appendingPathComponent("AgentIntegrations"), executable: executable,
                    environment: ProcessInfo.processInfo.environment).install()
            } catch { errorMessage = error.localizedDescription }
        }
        if !automation.isEnabled {
            automaticMatches = []
            hasCheckedAutomation = false
            automaticMonitoringError = nil
        } else {
            let agentIDs = automation.agentsEnabled ? CodingAgent.allCases.map { "agent:\($0.rawValue)" } : []
            let appIDs = automation.appsEnabled ? automation.applications.filter(\.isEnabled).map { "app:\($0.id)" } : []
            let commandIDs = automation.commandsEnabled ? automation.commands.filter(\.isEnabled).map { "command:\($0.id)" } : []
            let enabledIDs = Set(agentIDs + appIDs + commandIDs)
            automaticMatches.removeAll { !enabledIDs.contains($0.id) }
            if !automation.hasEnabledConditions { automaticMonitoringError = nil }
        }
        updateAutomaticSession()
        activityMonitor.update(configuration: automation)
    }

    private func updateAutomaticSession() {
        session.updateAutomatic(hasMatch: !automaticMatches.isEmpty,
                                enabled: automation.isEnabled && automation.hasEnabledConditions,
                                grace: automation.gracePeriod, now: Date())
        scheduleAutomaticExpiry()
        updatePowerState()
    }

    private func scheduleAutomaticExpiry() {
        automaticExpiryTask?.cancel()
        guard let expiry = session.automaticDeadline, expiry > Date() else { return }
        automaticExpiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                self?.updatePowerState()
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
        closedLidEnabled = enabled
        defaults.set(enabled, forKey: "closedLidEnabled")
        do { try updateDisplayState() }
        catch { errorMessage = error.localizedDescription }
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
                try updateDisplayState()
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
    }

    func refreshServices() {
        helperStatus = helper.status
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if pendingLidApproval, helperStatus == .enabled { setClosedLid(true) }
    }

    private func tick() {
        if let deadline, Date() >= deadline { setAwake(false) }
        else {
            updatePowerState()
            if isAwake { reconcile() }
        }
        refreshServices()
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let deadline, isManuallyAwake else { return }
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                self?.setAwake(false)
            } catch { /* A changed duration or stopped session cancels expiry. */ }
        }
    }

    private func reconcile() {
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
                        try await helper.renew()
                        try updateDisplayState()
                    } else if mayHaveLease {
                        try await helper.end()
                        mayHaveLease = false
                    }
                } catch {
                    helper.disconnect() // Helper also restores on disconnect or lease expiry.
                    mayHaveLease = false
                    if desired {
                        closedLidEnabled = false
                        defaults.set(false, forKey: "closedLidEnabled")
                        try? updateDisplayState()
                    }
                    errorMessage = error.localizedDescription
                }
                if observedRevision == revision { break }
            } while true
            reconcileTask = nil
        }
    }
}
