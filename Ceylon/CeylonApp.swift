import SwiftUI

@main
enum CeylonLauncher {
    static func main() {
        if CommandLine.arguments.contains("--ceylon-cursor-hook") { CursorHook.run() }
        else { CeylonApp.main() }
    }
}

struct CeylonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AwakeModel()

    var body: some Scene {
        MenuBarExtra {
            AwakeMenu(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
