// Offscreen native-window snapshots; never activates Ceylon or changes power settings.
// Usage: render-settings [output-directory]
import AppKit
import SwiftUI

@main
struct RenderSettings {
    @MainActor static func main() {
        do {
            try render()
        } catch {
            FileHandle.standardError.write(Data("Settings verification failed: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func render() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        try require(arguments.count <= 1 && arguments.allSatisfy { !$0.hasPrefix("--") },
                    "Usage: render-settings [output-directory]")

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: arguments.first ?? "/tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try require(SettingsTab.allCases.count == 3, "Expected three settings destinations.")
        var captures = 0
        var transitions = 0

        for (name, scheme, appearance) in [
            ("light", ColorScheme.light, NSAppearance.Name.aqua),
            ("dark", ColorScheme.dark, NSAppearance.Name.darkAqua)
        ] {
            for fixture in ["empty", "populated", "disabled", "battery", "adapter"] {
                let populated = fixture != "empty"
                let categoriesEnabled = fixture != "disabled"
                let suite = FileManager.default.temporaryDirectory.path + "/com.ceylon.SettingsPreview.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else {
                    throw failure("Couldn’t create isolated preferences.")
                }
                defer { defaults.removePersistentDomain(forName: suite) }

                var automation = AutomationConfiguration()
                automation.appsEnabled = categoriesEnabled
                automation.agentsEnabled = categoriesEnabled
                automation.commandsEnabled = categoriesEnabled
                if populated {
                    automation.applications = [
                        ApplicationRule(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: "/Applications/Xcode.app"),
                        ApplicationRule(name: "Safari", bundleIdentifier: "com.apple.Safari", path: "/Applications/Safari.app", isEnabled: false)
                    ]
                    automation.commands = [CommandRule(command: "wget"), CommandRule(command: "/usr/local/bin/a-very-long-command-name-for-layout-verification", isEnabled: false)]
                    automation.disabledAgents = [.cursor]
                    automation.customAgents = [CustomAgentRule(name: "Aider", script: CustomAgentScript.template),
                                               CustomAgentRule(name: "A custom agent with a very long name", script: "exit 1", isEnabled: false)]
                }
                // Seed only this suite before initialization; never start a session or monitor.
                defaults.setPersistentDomain([
                    "automation": try JSONEncoder().encode(automation),
                    "heatProtectionEnabled": populated,
                    "lowBatteryProtectionEnabled": populated,
                    "lowBatteryThreshold": 20,
                    "powerAdapterOnly": fixture == "adapter",
                    "endSessionOnSleep": populated,
                    "showMenuBarCountdown": populated,
                    "closedLidEnabled": false,
                    "agentAdaptersApproved": fixture != "adapter", // Also shows Agents without the plugin.
                    "checksForUpdates": fixture != "disabled",
                    "keepDisplayOn": false
                ], forName: suite)
                let installed: Set<AgentProduct> = switch fixture {
                case "empty": []
                case "battery": [.codex, .claudeCode, .openCode, .antigravity, .pi]
                default: Set(AgentProduct.allCases)
                }
                let model = AwakeModel(defaults: defaults, monitorAutomatically: false, installedAgents: { installed },
                                       thermalStateProvider: { populated && !categoriesEnabled ? .serious : .nominal },
                                       powerSourceProvider: {
                    PowerSourceState(source: fixture == "battery" || fixture == "adapter" ? .battery : .powerAdapter,
                                     batteryPercentage: fixture == "battery" ? 10 : 80)
                })
                let release = AppRelease(tag: "1.1", version: AppVersion("1.1")!)
                let updateState: Updater.State = switch fixture {
                case "populated": .available(release)
                case "disabled": .installing(release)
                case "battery": .failed(AppUpdateError.checkFailed.localizedDescription)
                case "adapter": .upToDate
                default: .idle
                }
                let updater = Updater(defaults: defaults, version: "1.0.0", state: updateState)
                let suffix = fixture == "empty" ? "" : "-\(fixture)"

                for tab in SettingsTab.allCases {
                    let context = "\(name)\(suffix), initial \(tab.title)"
                    let view = NSHostingView(rootView: SettingsView(model: model, updater: updater, selectedTab: tab).environment(\.colorScheme, scheme))
                    view.appearance = NSAppearance(named: appearance)
                    let size = paneSize(tab, configuration: model.automation)
                    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    defer {
                        window.contentView = nil
                        window.close()
                    }
                    window.title = tab.title
                    window.appearance = NSAppearance(named: appearance)
                    window.contentView = view
                    view.setFrameSize(size)
                    try verifyPane(tab, model: model, window: window, view: view, context: context)

                    // Verify every ordered pair on every fixture, using the real target/action.
                    for source in SettingsTab.allCases {
                        try select(source, model: model, window: window, view: view, context: context)
                        for destination in SettingsTab.allCases where destination != source {
                            try select(destination, model: model, window: window, view: view, context: "\(context), \(source.title) → \(destination.title)")
                            transitions += 1
                            try select(source, model: model, window: window, view: view, context: context)
                        }
                    }
                    try select(tab, model: model, window: window, view: view, context: context)
                    try require(!model.isAwake && !model.hasActiveSession && !model.closedLidEnabled,
                                "\(context): rendering must not start a keep-awake session.")
                    try capture(window, to: directory.appendingPathComponent("ceylon-settings-\(tab.rawValue)-\(name)\(suffix).png"))
                    captures += 1
                }
            }

            for agent in [nil, CustomAgentRule(name: "Aider", script: "#!/bin/sh\npgrep -axq aider")] {
                let view = NSHostingView(rootView: CustomAgentEditor(agent: agent, onSave: { _, _ in nil }).environment(\.colorScheme, scheme))
                view.appearance = NSAppearance(named: appearance)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.contentView = view
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                try capture(window, to: directory.appendingPathComponent("ceylon-agent-\(agent == nil ? "new" : "edit")-\(name).png"))
                window.close()
                captures += 1
            }
        }
        try require(captures == 34, "Unexpected capture count: \(captures).")
        print("Rendered \(captures) PNGs to \(directory.path); all three toolbar destinations and \(transitions) directed transitions passed in light/dark with empty/populated/thermal/battery/adapter fixtures. Native selection and pane sizes passed.")
    }

    private static func paneSize(_ tab: SettingsTab, configuration: AutomationConfiguration) -> NSSize {
        NSSize(width: 540, height: tab.contentHeight)
    }

    @MainActor private static func verifyToolbar(_ window: NSWindow, context: String) throws {
        guard let toolbar = window.toolbar else { throw failure("\(context): missing native toolbar.") }
        try require(window.toolbarStyle == .preference && toolbar.displayMode == .iconAndLabel,
                    "\(context): expected a native preference toolbar with icons and labels.")
        let identifiers = Set(SettingsTab.allCases.map(\.rawValue))
        let items = toolbar.items.filter { identifiers.contains($0.itemIdentifier.rawValue) }
        try require(items.count == 3 && Set(items.map { $0.itemIdentifier.rawValue }) == identifiers,
                    "\(context): General, Smart, and Advanced must each appear once.")
        let visible = Set((toolbar.visibleItems ?? []).map { $0.itemIdentifier.rawValue })
        try require(identifiers.isSubset(of: visible), "\(context): a destination is hidden in the toolbar overflow.")
        for tab in SettingsTab.allCases {
            guard let item = items.first(where: { $0.itemIdentifier.rawValue == tab.rawValue }),
                  let action = item.action else { throw failure("\(context): \(tab.title) has no action.") }
            try require(item.label == tab.title && item.image != nil && item.isEnabled &&
                        NSApp.target(forAction: action, to: item.target, from: item) != nil,
                        "\(context): \(tab.title) must have a label, icon, and enabled action target.")
        }
    }

    @MainActor private static func select(_ tab: SettingsTab, model: AwakeModel, window: NSWindow, view: NSView, context: String) throws {
        try verifyToolbar(window, context: context)
        guard let item = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == tab.rawValue }),
              let action = item.action else { throw failure("\(context): missing \(tab.title) toolbar action.") }
        try require(NSApp.sendAction(action, to: item.target, from: item), "\(context): \(tab.title) action was not handled.")
        try verifyPane(tab, model: model, window: window, view: view, context: context)
    }

    @MainActor private static func verifyPane(_ tab: SettingsTab, model: AwakeModel, window: NSWindow, view: NSView, context: String) throws {
        let expected = paneSize(tab, configuration: model.automation)
        try wait(view, message: {
            "\(context): expected \(tab.title) selected at \(expected); title=\(window.title), selected=\(window.toolbar?.selectedItemIdentifier?.rawValue ?? "nil"), fitting=\(view.fittingSize), bounds=\(view.bounds.size), native=\(window.contentLayoutRect.size)."
        }) {
            window.title == tab.title && window.toolbar?.selectedItemIdentifier?.rawValue == tab.rawValue &&
                matches(view.fittingSize, expected) && matches(view.bounds.size, expected) &&
                matches(window.contentLayoutRect.size, expected)
        }
        try verifyToolbar(window, context: context)
    }

    private static func matches(_ actual: NSSize, _ expected: NSSize) -> Bool {
        abs(actual.width - expected.width) < 1 && abs(actual.height - expected.height) < 1
    }

    @MainActor private static func wait(_ view: NSView, message: () -> String, until condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(2)
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            view.layoutSubtreeIfNeeded()
            if condition() { return }
        } while Date() < deadline
        throw failure(message())
    }

    @MainActor private static func capture(_ window: NSWindow, to url: URL) throws {
        guard let frame = window.contentView?.superview,
              let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            throw failure("Couldn’t create a bitmap for \(url.lastPathComponent).")
        }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw failure("Couldn’t encode \(url.lastPathComponent).")
        }
        try data.write(to: url)
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Ceylon.SettingsPreview", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
