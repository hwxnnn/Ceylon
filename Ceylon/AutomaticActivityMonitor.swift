import AppKit
import Combine

@MainActor
final class AutomaticActivityMonitor {
    struct ScanTimeout: LocalizedError {
        let startedAt: TimeInterval
        var errorDescription: String? { String(localized: "The process scan is taking too long. Ceylon will retry automatically.") }
    }

    static let retryWindow: TimeInterval = 10
    var onUpdate: (([AutomationMatch], Error?) -> Void)?
    /// Why custom agent scripts are failing, by rule.
    var onScriptFailures: (([UUID: String]) -> Void)?

    private var configuration: AutomationConfiguration?
    private let queue = DispatchQueue(label: "com.hwxnnn.ceylon.activity", qos: .utility)
    private var timer: AnyCancellable?
    private var observers: [AnyCancellable] = []
    private var generation = 0
    private var inFlightSince: TimeInterval?
    private var rescanRequested = false
    private var activity: NSObjectProtocol?
    private let agentActivity = AgentActivityDetector()
    private let customAgents: CustomAgentMonitor
    private let capture: (@Sendable () throws -> [RunningProcessInfo])?

    init(capture: (@Sendable () throws -> [RunningProcessInfo])? = nil,
         customAgents: CustomAgentMonitor? = nil) {
        self.capture = capture
        self.customAgents = customAgents ?? CustomAgentMonitor()
        self.customAgents.onUpdate = { [weak self] in
            guard let self else { return }
            onScriptFailures?(self.customAgents.failures)
            scan()
        }
        for notification in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: notification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.scan() }
                .store(in: &observers)
        }
    }

    func update(configuration: AutomationConfiguration?) {
        generation += 1
        self.configuration = configuration
        customAgents.update(rules: configuration?.enabledCustomAgents ?? [])
        onScriptFailures?(customAgents.failures)
        guard let configuration, configuration.hasEnabledConditions else {
            timer = nil
            endActivity()
            rescanRequested = false
            return
        }
        let observes = configuration.needsProcessScan || !configuration.enabledCustomAgents.isEmpty
        if observes, activity == nil {
            // Keep observation responsive without preventing system idle sleep.
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Watch Auto Mode rules")
        } else if !observes {
            endActivity()
        }
        if timer == nil {
            timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
                .sink { [weak self] _ in self?.scan() }
        }
        scan()
    }

    func stop() {
        generation += 1
        configuration = nil
        customAgents.update(rules: [])
        timer = nil
        endActivity()
        observers.removeAll()
        rescanRequested = false
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func scan() {
        guard let configuration, configuration.hasEnabledConditions else { return }
        customAgents.runDueScripts()
        if let startedAt = inFlightSince, configuration.needsProcessScan {
            // A blocked filesystem read cannot stop app observations or retain a match
            // forever. Keep one worker and discard its late result when it returns.
            rescanRequested = true
            if ProcessInfo.processInfo.systemUptime - startedAt >= 2 {
                publishApplications(configuration, error: ScanTimeout(startedAt: startedAt))
            }
            return
        }
        rescanRequested = false
        guard configuration.needsProcessScan else {
            publishApplications(configuration, error: nil)
            return
        }
        let startedAt = ProcessInfo.processInfo.systemUptime
        inFlightSince = startedAt
        let generation = generation
        let applications = configuration.appsEnabled || !configuration.enabledAgents.isEmpty ? Self.runningApplications() : []
        let detector = agentActivity

        queue.async { [weak self, capture] in
            var processes: [RunningProcessInfo] = []
            var scanError: Error?
            do {
                let commands = configuration.commandsEnabled && configuration.commands.contains(where: \.isEnabled)
                processes = try capture?() ?? ProcessSnapshot.capture(includingLaunchPaths: commands)
            } catch { scanError = error }
            let agents = !configuration.enabledAgents.isEmpty && scanError == nil
                ? detector.activeAgents(processes: processes, applications: applications,
                                        products: configuration.enabledAgents) : []
            let matches = AutomationMatcher.matches(configuration: configuration, applications: applications,
                                                    processes: processes, activeAgents: agents)
            Task { @MainActor [weak self, scanError] in
                guard let self else { return }
                inFlightSince = nil
                if generation == self.generation {
                    if ProcessInfo.processInfo.systemUptime - startedAt >= Self.retryWindow {
                        publishApplications(configuration, error: ScanTimeout(startedAt: startedAt))
                        rescanRequested = true
                    } else {
                        publish(matches, configuration, error: scanError)
                    }
                }
                if rescanRequested { scan() }
            }
        }
    }

    private func publishApplications(_ configuration: AutomationConfiguration, error: Error?) {
        let applications = configuration.appsEnabled ? Self.runningApplications() : []
        publish(AutomationMatcher.matches(configuration: configuration, applications: applications, processes: []),
                configuration, error: error)
    }

    private func publish(_ matches: [AutomationMatch], _ configuration: AutomationConfiguration, error: Error?) {
        let matches = matches + configuration.enabledCustomAgents.filter { customAgents.isWorking($0.id) }.map {
            AutomationMatch(id: $0.matchID, title: $0.name, detail: "custom agent")
        }
        // Finding nothing isn't an answer until every script has reported once. Each one times out, so this ends.
        if matches.isEmpty, error == nil, customAgents.isWaitingForFirstResult { return }
        onUpdate?(matches, error)
    }

    static func runningApplications() -> [RunningApplicationInfo] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let identifier = app.bundleIdentifier, let url = app.bundleURL else { return nil }
            return RunningApplicationInfo(processID: app.processIdentifier, bundleIdentifier: identifier, path: url.path)
        }
    }
}
