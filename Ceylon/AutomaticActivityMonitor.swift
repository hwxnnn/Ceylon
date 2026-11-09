import AppKit
import Combine

@MainActor
final class AutomaticActivityMonitor {
    var onUpdate: ((Result<[AutomationMatch], Error>) -> Void)?

    private var configuration = AutomationConfiguration()
    private let queue = DispatchQueue(label: "com.hwxnnn.ceylon.activity", qos: .utility)
    private var timer: AnyCancellable?
    private var observers: [AnyCancellable] = []
    private var generation = 0
    private var inFlight = false
    private var rescanRequested = false
    private var activity: NSObjectProtocol?
    private let agentActivity = AgentActivityDetector()

    init() {
        for notification in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: notification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.scan() }
                .store(in: &observers)
        }
    }

    func update(configuration: AutomationConfiguration) {
        generation += 1
        self.configuration = configuration
        guard configuration.isEnabled && configuration.hasEnabledConditions else {
            timer = nil
            endActivity()
            rescanRequested = false
            return
        }
        if configuration.needsProcessScan, activity == nil {
            // Keep process observation responsive without preventing system idle sleep.
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Watch automatic keep-awake rules")
        } else if !configuration.needsProcessScan {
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
        configuration.isEnabled = false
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
        guard configuration.isEnabled && configuration.hasEnabledConditions else { return }
        guard !inFlight else { rescanRequested = true; return }
        inFlight = true
        rescanRequested = false
        let generation = generation
        let configuration = configuration
        let applications = configuration.appsEnabled || configuration.agentsEnabled ? Self.runningApplications() : []
        let detector = agentActivity

        queue.async { [weak self] in
            let result = Result {
                let processes = configuration.needsProcessScan ? try ProcessSnapshot.capture() : []
                let agents = configuration.agentsEnabled ? detector.activeAgents(processes: processes, applications: applications) : []
                return AutomationMatcher.matches(configuration: configuration, applications: applications, processes: processes, activeAgents: agents)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                inFlight = false
                if generation == self.generation { onUpdate?(result) }
                if rescanRequested { scan() }
            }
        }
    }

    static func runningApplications() -> [RunningApplicationInfo] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let identifier = app.bundleIdentifier, let url = app.bundleURL else { return nil }
            return RunningApplicationInfo(processID: app.processIdentifier, bundleIdentifier: identifier, path: url.path)
        }
    }
}
