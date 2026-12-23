import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var model: AwakeModel
    @State private var selectedTab: SettingsTab
    @State private var confirmingRemoval = false
    @State private var removalFinished = false
    @State private var isRemoving = false
    @State private var confirmingRelaunch = false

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
                        .help("Pauses manual sessions and Auto Awake at or below the selected battery level while unplugged. Sessions resume on power or above the limit; session timers continue while paused.")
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
                        .help("Pauses manual sessions and Auto Awake on battery or UPS power. Sessions resume when a power adapter is connected; session timers continue while paused.")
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
                        .help("Ends the manual session when the Mac goes to sleep, so it won’t resume after waking. Auto Awake rules remain enabled. Closing the lid won’t end a session if closed-lid mode prevents sleep.")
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
                    .help("Set to Auto switches a finished timed session to Auto Awake, which keeps the Mac awake while a rule matches. Go to sleep ends the session so the Mac sleeps normally.")
                }
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Menu bar:")
                Toggle("Show remaining time", isOn: $model.showMenuBarCountdown)
                    .help("Shows the remaining time next to the cup during a timed manual session. Hidden for indefinite, Auto Awake, and paused sessions.")
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Language:")
                Picker("Language", selection: Binding(
                    get: { model.language },
                    set: { language in
                        model.language = language
                        confirmingRelaunch = model.languageNeedsRelaunch
                    }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.title).tag(language)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .confirmationDialog("Reopen Ceylon to change the language?", isPresented: $confirmingRelaunch) {
                    Button("Reopen Now") {
                        do { try Relaunch.quitAndOpen() } catch { model.errorMessage = error.localizedDescription }
                    }
                    Button("Later", role: .cancel) {}
                } message: {
                    if model.hasActiveSession {
                        Text("Reopening ends the current session. If you choose Later, the language changes the next time Ceylon opens.")
                    } else {
                        Text("If you choose Later, the language changes the next time Ceylon opens.")
                    }
                }
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Uninstall:")
                HStack(spacing: 8) {
                    Button("Uninstall Agent Plugin") { model.removePlugin() }
                        .disabled(isRemoving || !model.isPluginInstalled)
                        .help("Turns off agent detection and removes only what the plugin added to your agents.")
                    Button("Remove Ceylon’s Components…") { confirmingRemoval = true }
                        .disabled(isRemoving)
                    .help("Ends keep-awake sessions and removes the agent plugin and Ceylon’s entries in Login Items & Extensions, so Ceylon can be moved to the Trash.")
                }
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
            Text("Keep-awake sessions end, and the agent plugin and Ceylon’s entries in Login Items & Extensions are removed.")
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
                    .help("Keeps the Mac awake with the lid shut. Without an external display, the built-in screen dims to zero. With one connected, Keep display on controls display sleep. Turns on Heat Protection. Ceylon must be in Applications and allowed in System Settings.")

                    if model.helperStatus == .requiresApproval ||
                        (model.closedLidEnabled && model.helperStatus != .enabled) {
                        Button("Allow Ceylon in System Settings…") { model.openHelperApproval() }
                    }
                }
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("Timer buttons:")
                TimerChoicesEditor(model: model)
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

/// Four fields for the times in the menu. Each is saved on Return or when it loses focus, and goes back if it can't be used.
private struct TimerChoicesEditor: View {
    @ObservedObject var model: AwakeModel
    @State private var texts: [String] = []
    @State private var problem: String?
    @FocusState private var focused: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(model.timerChoices.indices, id: \.self) { index in
                    TextField("Time \(index + 1)", text: Binding(
                        get: { texts.indices.contains(index) ? texts[index] : model.timerChoices[index].fieldText },
                        set: { if texts.indices.contains(index) { texts[index] = $0 } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.center)
                    .frame(width: 78)
                    .focused($focused, equals: index)
                    .onSubmit { save(index) }
                }
            }
            .help("The times in the menu. Enter minutes, or a time such as 1h 30m, up to 24 hours. A running countdown isn’t changed.")
            if let problem {
                Text(problem)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: showSaved)
        .onChange(of: focused) { old, _ in if let old { save(old) } }
        .onDisappear { if let focused { save(focused) } }
    }

    private func showSaved() { texts = model.timerChoices.map(\.fieldText) }

    private func save(_ index: Int) {
        guard texts.indices.contains(index), texts[index] != model.timerChoices[index].fieldText else { return }
        if let choice = SessionDuration(text: texts[index]), choice.isTimed {
            problem = model.setTimerChoice(choice, at: index) ? nil : String(localized: "Another button already has that time.")
        } else {
            problem = String(localized: "Enter a time from 1 minute to 24 hours, such as 45 or 1h 30m.")
        }
        showSaved()
    }
}

#Preview { SettingsView(model: AwakeModel(monitorAutomatically: false)) }
