import AppKit

/// Checks for new versions and, once the user agrees, replaces this copy of Ceylon and reopens it.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle, checking, upToDate, available(AppRelease), installing(AppRelease)
        case failed(String)
    }

    @Published private(set) var state: State
    @Published var isReviewingFailure = false
    @Published var checksAutomatically: Bool {
        didSet {
            defaults.set(checksAutomatically, forKey: "checksForUpdates")
            schedule()
        }
    }
    let currentVersion: AppVersion?
    /// The version to offer, if there's a newer one.
    var available: AppRelease? { if case .available(let release) = state { release } else { nil } }
    var isBusy: Bool {
        switch state {
        case .checking, .installing: true
        default: false
        }
    }

    private let defaults: UserDefaults
    private let source: AppUpdateSource
    private let app: URL
    private var schedulingTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, source: AppUpdateSource = AppUpdateSource(), app: URL = Bundle.main.bundleURL,
         version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, state: State = .idle) {
        self.defaults = defaults
        self.source = source
        self.app = app
        self.state = state
        currentVersion = version.flatMap(AppVersion.init)
        checksAutomatically = defaults.object(forKey: "checksForUpdates") as? Bool ?? true
    }

    /// Checks now and once a day, or again after an hour if that failed.
    func schedule() {
        schedulingTask?.cancel()
        guard checksAutomatically else { return }
        schedulingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let succeeded = await self?.check(quietly: true) else { return }
                try? await Task.sleep(for: .seconds(succeeded ? 86_400 : 3_600))
            }
        }
    }

    /// A quiet check updates an existing status but doesn't show progress or report a new error.
    @discardableResult
    func check(quietly: Bool = false) async -> Bool {
        guard !isBusy else { return true }
        let previous = state
        if !quietly { state = .checking }
        do {
            let release = try await source.latestRelease()
            // An update may have started during a quiet check.
            guard state == (quietly ? previous : .checking) else { return true }
            if let currentVersion, release.version > currentVersion { state = .available(release) }
            else if !quietly || previous != .idle { state = .upToDate }
            return true
        } catch {
            Log.app.error("Update check failed: \(Log.english(error.localizedDescription), privacy: .public)")
            if !quietly { state = .failed(error.localizedDescription) }
            return false
        }
    }

    /// Both entry points use the same nonblocking confirmation and failure path.
    func install(_ release: AppRelease, model: AwakeModel) async {
        guard available == release, !model.isShuttingDown else { return }
        state = .installing(release)
        do {
            guard AppUpdateSource.canReplace(app) else { throw AppUpdateError.wrongFolder }
            let temporary = try AppUpdateSource.temporaryFolder(for: app)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let update = try await source.download(release, to: temporary)
            // An editor may have opened while the download was in progress.
            try checkForOpenSheets(model: model)
            try Relaunch.reopenOnExit(app)
            // The helper trusts only a running app that still matches its files. Block new edits during shutdown.
            await model.shutdown()
            do {
                try AppUpdateSource.replace(app, with: update)
                Log.app.notice("Updated to \(release.version.description, privacy: .public). Reopening.")
            } catch {
                // This instance has already stopped. Report the failure in the reopened copy.
                Log.app.error("Replacing Ceylon failed: \(error.localizedDescription, privacy: .public)")
                defaults.set(true, forKey: "updateReplacementFailed")
            }
            Relaunch.quit()
        } catch {
            // Keep the main actor free for scans and renewals while the error is on screen.
            Log.app.error("Update failed: \(Log.english(error.localizedDescription), privacy: .public)")
            state = .failed(error.localizedDescription)
        }
    }

    func checkForOpenSheets(model: AwakeModel) throws {
        guard !model.isShuttingDown, NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.attachedSheet != nil || $0.sheetParent != nil }) else {
            throw AppUpdateError.sheetOpen
        }
    }

    func reportPreviousFailure(to model: AwakeModel) {
        guard defaults.bool(forKey: "updateReplacementFailed") else { return }
        defaults.removeObject(forKey: "updateReplacementFailed")
        model.errorMessage = AppUpdateError.installFailed.localizedDescription
    }
}
