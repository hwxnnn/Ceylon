import AppKit

enum Relaunch {
    /// Quits normally, so sessions and the sleep setting are cleaned up, then opens the app once this process has exited.
    @MainActor static func quitAndOpen(_ app: URL = Bundle.main.bundleURL) throws {
        try reopenOnExit(app)
        quit()
    }

    /// Schedule this before shutting down so a launch failure leaves the current copy usable.
    static func reopenOnExit(_ app: URL) throws {
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                              "ceylon-relaunch", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try relaunch.run()
    }

    @MainActor static func quit() {
        // Quit cleanup runs on the main queue, which stays blocked if this was called from it. A run loop block doesn't hold it.
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }
}
