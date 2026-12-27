import AppKit

/// Closed-lid mode's helper and the Cursor and Antigravity hooks reference the app's location, so offer to install
/// Ceylon in Applications when it runs from Downloads, a disk image, or a translocated path.
enum ApplicationsFolder {
    private static let suppressionKey = "skipMoveToApplications"

    @MainActor static func offerMoveIfNeeded() {
        #if !DEBUG
        let source = Bundle.main.bundleURL
        guard !isInstalled(source), !UserDefaults.standard.bool(forKey: suppressionKey) else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Move Ceylon to Applications?")
        alert.informativeText = String(localized: "Keep awake with lid closed and the agent plugin work only when Ceylon is in the Applications folder.")
        alert.addButton(withTitle: String(localized: "Move to Applications"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        alert.showsSuppressionButton = true
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: suppressionKey) }
        guard response == .alertFirstButtonReturn else { return }
        do {
            try move(source)
        } catch {
            Log.app.error("Move to Applications failed: \(error.localizedDescription, privacy: .public)")
            let failure = NSAlert()
            failure.messageText = String(localized: "Ceylon couldn’t move itself")
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
        #endif
    }

    static func isInstalled(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        guard !path.contains("/AppTranslocation/") else { return false }
        let userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApplications + "/")
    }

    @MainActor private static func move(_ source: URL) throws {
        let manager = FileManager.default
        let destination = URL(fileURLWithPath: "/Applications").appendingPathComponent(source.lastPathComponent)
        try AppUpdateSource().installCopy(of: source, at: destination, isRunning: { target in
            NSRunningApplication.runningApplications(withBundleIdentifier: HelperIdentity.app).contains {
                !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path
            }
        }, prepare: removeQuarantine)
        try Relaunch.quitAndOpen(destination)
        // A translocated source is a read-only mirror. Leave downloads on disk if scheduling the relaunch failed.
        if !source.path.contains("/AppTranslocation/"), !source.path.hasPrefix("/Volumes/") {
            try? manager.trashItem(at: source, resultingItemURL: nil)
        }
    }

    private static func removeQuarantine(_ destination: URL) throws {
        // A copy keeps the download quarantine, which would translocate the moved app again.
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-d", "-r", "com.apple.quarantine", destination.path]
        xattr.standardError = FileHandle.nullDevice
        try xattr.run()
        xattr.waitUntilExit()
        guard xattr.terminationStatus == 0 else { throw AppMoveError.invalidCopy }
    }
}
