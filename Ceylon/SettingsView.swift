import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var model: AwakeModel
    @State private var selectedTab: SettingsTab
    @State private var confirmingRemoval = false
    @State private var removalFinished = false
    @State private var isRemoving = false

    init(model: AwakeModel, selectedTab: SettingsTab = .general) {
        self.model = model
        _selectedTab = State(initialValue: selectedTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabs(selection: $selectedTab)
                .frame(width: 0, height: 0)
            switch selectedTab {
            case .general: settingsPane { general }
            case .smart: settingsPane { SmartSettingsView(model: model) }
            case .advanced: settingsPane { advanced }
            }
        }
        .frame(width: 540, height: selectedTab.contentHeight)
        .onAppear { model.refreshServices() }
    }

    private func settingsPane<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content()
                if let message = model.errorMessage {
                    HStack(alignment: .top, spacing: 12) {
                        Text(message)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss") { model.errorMessage = nil }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var advanced: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 20) {
            GridRow(alignment: .firstTextBaseline) {
                Text("Safety:")
                    .gridColumnAlignment(.trailing)
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Heat Protection", isOn: $model.heatProtectionEnabled)
                        .help("Pauses all keep-awake activity when macOS reports serious or critical thermal pressure. Active sessions resume when your Mac cools; session timers continue while paused.")
                    if model.isHeatProtectionActive {
                        Text("Keep-awake paused while your Mac cools.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 340, alignment: .leading)
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Battery:")
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Pause at low battery", isOn: $model.lowBatteryProtectionEnabled)
                        .help("Pauses manual and automatic keep-awake at or below the selected battery level while unplugged. Sessions resume on power or above the limit; session timers continue while paused.")
                    HStack(spacing: 8) {
                        Text("Pause at:")
                        Picker("Low battery limit", selection: $model.lowBatteryThreshold) {
                            ForEach(LowBatteryThreshold.allCases) { threshold in
                                Text(threshold.title).tag(threshold)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 80)
                    }
                    .padding(.leading, 18)
                    .disabled(!model.lowBatteryProtectionEnabled)
                    Toggle("Only keep awake on power adapter", isOn: $model.powerAdapterOnly)
                        .help("Pauses manual and automatic keep-awake on battery or UPS power. Sessions resume when a power adapter is connected; session timers continue while paused.")
                    if let reason = model.pauseReason, reason != .heatProtection {
                        Text(reason.automationStatus)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Sessions:")
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("End manual sessions when Mac sleeps", isOn: $model.endSessionOnSleep)
                        .help("Ends the manual session when the Mac goes to sleep, so it won’t resume after waking. Automatic rules remain enabled. Closing the lid won’t end a session if closed-lid mode prevents sleep.")
                    HStack(spacing: 8) {
                        Text("When countdown ends:")
                        Picker("When countdown ends", selection: $model.countdownEndAction) {
                            ForEach(CountdownEndAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .help("Set to Auto checks for matching rules before releasing the hold. Go to sleep ends the session and lets the Mac sleep normally.")
                }
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Menu bar:")
                Toggle("Show session countdown", isOn: $model.showMenuBarCountdown)
                    .help("Shows the remaining time next to the cup during a timed manual session. Hidden for indefinite, automatic, and paused sessions.")
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Uninstall:")
                Button("Remove Ceylon’s Components…") { confirmingRemoval = true }
                    .disabled(isRemoving)
                    .help("Ends keep-awake sessions and removes the closed-lid helper, agent adapters, and login item, so Ceylon can be moved to the Trash.")
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .center)
        .confirmationDialog("Remove Ceylon’s components?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) {
                isRemoving = true
                Task {
                    removalFinished = await model.removeSystemComponents()
                    isRemoving = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keep-awake sessions end, and the closed-lid helper, agent adapters, and login item are removed.")
        }
        .alert("Ceylon’s components were removed", isPresented: $removalFinished) {
            Button("Quit Ceylon") { NSApp.terminate(nil) }
            Button("Keep Open", role: .cancel) {}
        } message: {
            Text("Quit Ceylon and move it to the Trash to finish uninstalling.")
        }
    }

    private var general: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 20) {
            GridRow(alignment: .firstTextBaseline) {
                Text("Startup:")
                    .gridColumnAlignment(.trailing)
                Toggle("Open Ceylon at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
            }
            GridRow(alignment: .top) {
                Text("While awake:")
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Keep display on", isOn: $model.keepDisplayOn)
                    Toggle("Keep awake with lid closed", isOn: Binding(
                        get: { model.closedLidEnabled },
                        set: { model.setClosedLid($0) }
                    ))
                    .help("Keeps the Mac and display awake with built-in brightness at zero while the lid is closed. Brightness returns when opened. Turns on Heat Protection. Requires Ceylon in Applications and helper approval.")

                    if model.helperStatus == .requiresApproval ||
                        (model.closedLidEnabled && model.helperStatus != .enabled) {
                        Button("Allow Helper in System Settings…") { model.openHelperApproval() }
                    }
                }
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Keep unlocked:")
                Button("Lock Screen Settings…") { model.openLockSettings() }
                    .help("Set “Require password after screen saver begins or display is turned off” to Never. This is a system-wide setting; Ceylon cannot unlock a locked Mac.")
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

#Preview { SettingsView(model: AwakeModel(monitorAutomatically: false)) }
