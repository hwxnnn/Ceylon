import SwiftUI

@main
enum CeylonLauncher {
    static func main() {
        if CommandLine.arguments.contains("--ceylon-cursor-hook") { AgentHook.run(.cursor) }
        else if CommandLine.arguments.contains("--ceylon-antigravity-hook") { AgentHook.run(.antigravity) }
        else if let status = CustomAgentCommand.run(CommandLine.arguments) { exit(status) }
        else { CeylonApp.main() }
    }
}

struct CeylonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            AwakeMenu(model: delegate.model, updater: delegate.updater)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: delegate.model, updater: delegate.updater)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Owned here so every quit path, including logout and restart, can restore system state.
    let model = AwakeModel()
    let updater = Updater()
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        RunLoop.main.perform { MainActor.assumeIsolated { ApplicationsFolder.offerMoveIfNeeded() } }
        updater.reportPreviousFailure(to: model)
        updater.schedule()
        model.receiveCustomAgents()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.hasShutDown { return .terminateNow }
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        var replied = false
        let reply = {
            guard !replied else { return }
            replied = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await model.shutdown()
            reply()
        }
        // Never block logout for long; the helper also restores sleep when the connection drops.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            if !replied { Log.app.error("Quit cleanup timed out.") }
            reply()
        }
        return .terminateLater
    }
}
