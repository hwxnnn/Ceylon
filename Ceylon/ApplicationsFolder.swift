import AppKit

/// Closed-lid mode's helper and Cursor's hook both reference the app's location, so offer to install
/// Ceylon in Applications when it runs from Downloads, a disk image, or a translocated path.
enum ApplicationsFolder {
    private static let suppressionKey = "skipMoveToApplications"

    @MainActor static func offerMoveIfNeeded() {
        #if !DEBUG
        let source = Bundle.main.bundleURL
        guard !isInstalled(source), !UserDefaults.standard.bool(forKey: suppressionKey) else { return }
        let alert = NSAlert()
        alert.messageText = "Move Ceylon to Applications?"
        alert.informativeText = "Keep awake with lid closed and agent adapters work only when Ceylon is in the Applications folder."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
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
            failure.messageText = "Ceylon couldn’t move itself"
            failure.informativeText = "Quit Ceylon, then drag it into the Applications folder in Finder."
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
        if manager.fileExists(atPath: destination.path) { try manager.trashItem(at: destination, resultingItemURL: nil) }
        try manager.copyItem(at: source, to: destination)
        // A copy keeps the download quarantine, which would translocate the moved app again.
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-d", "-r", "com.apple.quarantine", destination.path]
        xattr.standardError = FileHandle.nullDevice
        try xattr.run()
        xattr.waitUntilExit()
        // A translocated source is a read-only mirror; the original stays wherever the user downloaded it.
        if !source.path.contains("/AppTranslocation/"), !source.path.hasPrefix("/Volumes/") {
            try? manager.trashItem(at: source, resultingItemURL: nil)
        }
        // Relaunch from Applications once this process has exited.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                              "ceylon-relaunch", String(ProcessInfo.processInfo.processIdentifier), destination.path]
        try relaunch.run()
        NSApp.terminate(nil)
    }
}
