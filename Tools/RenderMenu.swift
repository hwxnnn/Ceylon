// Isolated native panel snapshots. Active fixtures hold only an idle-sleep assertion.
import AppKit
import SwiftUI

@main
struct RenderMenu {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reduceMotion = CommandLine.arguments.contains("--reduce-motion")
        var captures = 0
        for (theme, scheme, appearance) in [
            ("light", ColorScheme.light, NSAppearance.Name.aqua),
            ("dark", ColorScheme.dark, NSAppearance.Name.darkAqua)
        ] {
            for state in ["idle", "indefinitely", "timed", "automatic", "waiting", "cooling", "battery", "adapter", "error"] {
                let suite = FileManager.default.temporaryDirectory.path + "/com.ceylon.MenuPreview.\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                let model = AwakeModel(defaults: defaults, monitorAutomatically: false,
                                       thermalStateProvider: { state == "cooling" ? .serious : .nominal },
                                       powerSourceProvider: { PowerSourceState(source: .battery, batteryPercentage: 10) })
                defer { model.setAwake(false) }
                if state == "indefinitely" {
                    model.duration = .indefinitely
                    model.setAwake(true)
                } else if state == "timed" {
                    model.duration = .thirtyMinutes
                    model.setAwake(true)
                } else if state == "cooling" {
                    model.heatProtectionEnabled = true
                    model.setAwake(true)
                } else if state == "battery" || state == "adapter" {
                    model.lowBatteryProtectionEnabled = true
                    model.powerAdapterOnly = state == "adapter"
                    model.setAwake(true)
                } else if state == "automatic" || state == "waiting" {
                    model.duration = .automatic
                    model.setAwake(true)
                    let matches = state == "automatic" ? [AutomationMatch(id: "agent:Codex", title: "Codex")] : []
                    model.applyAutomaticScan(matches: matches, error: nil)
                } else if state == "error" {
                    model.errorMessage = "macOS couldn’t start the keep-awake session. Try again."
                }
                let view = NSHostingView(rootView: AwakeMenu(model: model)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, scheme)
                    .environment(\._accessibilityReduceMotion, reduceMotion))
                view.appearance = NSAppearance(named: appearance)
                let size = view.fittingSize
                precondition(abs(size.width - AwakeMenu.panelWidth) < 1)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer {
                    window.contentView = nil
                    window.close()
                }
                window.appearance = NSAppearance(named: appearance)
                window.contentView = view
                view.setFrameSize(size)
                view.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                guard let frame = window.contentView?.superview else {
                    throw NSError(domain: "Ceylon.MenuPreview", code: 1)
                }
                let contentBounds = frame.convert(view.bounds, from: view)
                guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: contentBounds) else {
                    throw NSError(domain: "Ceylon.MenuPreview", code: 1)
                }
                frame.cacheDisplay(in: contentBounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: directory.appendingPathComponent("ceylon-menu-\(theme)-\(state).png"))
                captures += 1
            }
        }
        print("Rendered \(captures) menu PNGs to \(directory.path) in light/dark with idle, indefinitely, timed, matching Auto, waiting Auto, cooling, battery, adapter, and error states.")
    }
}
