// Isolated native panel snapshots. Active fixtures hold only an idle-sleep assertion.
import AppKit
import SwiftUI
import ServiceManagement

/// Never request a real lease. Exercise a failed renewal with a matching Auto rule.
@MainActor
private final class UnavailableHelper: ClosedLidHelper, LidStateProviding {
    let isClosed = false
    let closingCausesSleep = false
    let status = SMAppService.Status.enabled
    var onConnectionLoss: (() -> Void)?
    func register() throws {}
    func openApprovalSettings() {}
    func unregister() async throws {}
    func renew() async throws { throw CocoaError(.xpcConnectionInterrupted) }
    func end() async throws -> Bool { false }
    func disconnect() {}
}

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
            for state in ["idle", "indefinitely", "timed", "automatic", "lid-warning", "waiting", "cooling", "battery", "adapter", "error", "update", "updating"] {
                let suite = FileManager.default.temporaryDirectory.path + "/com.ceylon.MenuPreview.\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set(state == "lid-warning", forKey: "closedLidEnabled")
                let helper = UnavailableHelper()
                let model = AwakeModel(defaults: defaults, monitorAutomatically: false, helper: helper, lid: helper,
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
                    model.lowBatteryProtectionEnabled = state == "battery"
                    model.powerAdapterOnly = state == "adapter"
                    model.setAwake(true)
                } else if state == "automatic" || state == "waiting" || state == "lid-warning" {
                    model.duration = .automatic
                    model.setAwake(true)
                    let matches = state != "waiting" ? [AutomationMatch(id: "agent:Codex", title: "Codex")] : []
                    model.applyAutomaticScan(matches: matches, error: nil)
                } else if state == "error" {
                    model.errorMessage = "macOS couldn’t start the keep-awake session. Try again."
                }
                let release = AppRelease(tag: "1.1", version: AppVersion("1.1")!)
                let updater = Updater(defaults: defaults, version: "1.0.0",
                                      state: state == "update" ? .available(release) : state == "updating" ? .installing(release) : .idle)
                let view = NSHostingView(rootView: AwakeMenu(model: model, updater: updater)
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
                if state == "lid-warning" {
                    precondition(model.showsLidWarning && model.automaticMatches.count == 1)
                }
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
        print("Rendered \(captures) menu PNGs to \(directory.path) in light/dark with idle, indefinitely, timed, matching Auto, unconfirmed lid protection, waiting Auto, cooling, battery, adapter, error, and update states.")
    }
}
