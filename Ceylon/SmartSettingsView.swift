import SwiftUI
import UniformTypeIdentifiers

struct SmartSettingsView: View {
    @ObservedObject var model: AwakeModel
    @State private var selectedApplication: UUID?
    @State private var selectedCommand: UUID?
    @State private var command = ""
    @State private var commandError: String?
    @State private var confirmingAdapters = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Toggle("Keep awake automatically", isOn: $model.automation.isEnabled)
                Spacer()
                if model.automation.isEnabled {
                    Text(model.automationStatus)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help(model.automaticMatches.map(\.title).joined(separator: ", "))
                }
            }

            GroupBox("Apps") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Keep awake when an app is open", isOn: $model.automation.appsEnabled)

                    VStack(alignment: .leading, spacing: 8) {
                        List(selection: $selectedApplication) {
                            ForEach($model.automation.applications) { $rule in
                                Toggle(rule.name, isOn: $rule.isEnabled)
                                    .tag(rule.id)
                                    .help(rule.path)
                            }
                        }
                        .listStyle(.bordered(alternatesRowBackgrounds: !model.automation.applications.isEmpty))
                        .frame(height: 72)
                        .overlay {
                            if model.automation.applications.isEmpty {
                                Text("No apps selected")
                                    .foregroundStyle(.secondary)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel("Apps that keep the Mac awake while open")

                        HStack {
                            Button("Add App…", action: chooseApplications)
                            Button("Remove", action: removeApplication)
                                .disabled(selectedApplication == nil)
                        }
                    }
                    .disabled(!model.automation.appsEnabled)
                }
                .padding(8)
            }

            GroupBox("Agents") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Keep awake when an agent is running", isOn: $model.automation.agentsEnabled)

                    HStack {
                        Text("Codex, Claude Code, Cursor, OpenCode, Pi")
                        Spacer()
                        Text("Desktop and CLI")
                            .foregroundStyle(.secondary)
                    }
                    .disabled(!model.automation.agentsEnabled)

                    if !model.adapterTools.isEmpty || !model.installedAdapters.isEmpty {
                        adapterRow
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .help("When enabled, all supported agents are monitored. Only active work keeps the Mac awake; idle chats don’t count.")
            }

            GroupBox("Commands") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Keep awake when a command is running", isOn: $model.automation.commandsEnabled)

                    VStack(alignment: .leading, spacing: 8) {
                        List(selection: $selectedCommand) {
                            ForEach($model.automation.commands) { $rule in
                                Toggle(isOn: $rule.isEnabled) {
                                    Text(rule.command)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .tag(rule.id)
                                .help(rule.command)
                            }
                        }
                        .listStyle(.bordered(alternatesRowBackgrounds: !model.automation.commands.isEmpty))
                        .frame(height: 72)
                        .overlay {
                            if model.automation.commands.isEmpty {
                                Text("No commands added")
                                    .foregroundStyle(.secondary)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel("Commands that keep the Mac awake while running")

                        HStack(spacing: 8) {
                            TextField("Name or full path", text: $command)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(addCommand)
                                .onChange(of: command) { _, _ in commandError = nil }
                                .accessibilityLabel("Command name or full executable path")
                                .help("Enter an exact command name or executable path, without arguments.")
                            Button("Add", action: addCommand)
                                .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Remove", action: removeCommand)
                                .disabled(selectedCommand == nil)
                        }

                        if let commandError {
                            Text(commandError)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .disabled(!model.automation.commandsEnabled)
                }
                .padding(8)
            }

            HStack {
                Text("Allow sleep:")
                Picker("Allow sleep after activity ends", selection: $model.automation.gracePeriod) {
                    ForEach(AutomationGracePeriod.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                .labelsHidden()
                .frame(width: 190, alignment: .leading)
                .help("Starts after the last automatic match ends. Manual timers continue independently.")
            }

            if let error = model.automaticMonitoringError {
                Text(error)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .onAppear { model.refreshAgentAdapters() }
        .confirmationDialog("Install activity adapters?", isPresented: $confirmingAdapters) {
            Button("Install") { model.installAgentAdapters() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(adapterChanges)
        }
    }

    private var adapterRow: some View {
        HStack {
            Text(model.agentAdaptersApproved ? "Adapters installed for \(names(model.installedAdapters))"
                                             : "\(names(model.adapterTools)) \(model.adapterTools.count == 1 ? "needs" : "need") an adapter")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if model.agentAdaptersApproved {
                Button("Remove Adapters") { model.removeAgentAdapters() }
                    .help("Removes Ceylon’s hook entries and adapter files. Other hooks and extensions are kept.")
            } else {
                Button("Install Adapters…") { confirmingAdapters = true }
                    .help("Cursor, OpenCode, and Pi report agent activity through a small local adapter. Codex and Claude Code don’t need one.")
            }
        }
    }

    private var adapterChanges: String {
        let changes = model.adapterTools.map { tool -> String in
            switch tool {
            case .cursor: "Cursor: adds hook entries to ~/.cursor/hooks.json and keeps a backup of the original."
            case .opencode: "OpenCode: adds plugins/ceylon-activity.js to its configuration folder."
            case .pi: "Pi: adds extensions/ceylon-activity.js to its agent folder."
            }
        }
        return (changes + ["Adapters record only whether an agent is working, never prompts or tool contents. You can remove them here at any time."])
            .joined(separator: "\n\n")
    }

    private func names(_ tools: [AgentIntegrationInstaller.Tool]) -> String {
        ListFormatter.localizedString(byJoining: tools.map(\.rawValue))
    }

    private func removeApplication() {
        guard let selectedID = selectedApplication else { return }
        model.automation.applications.removeAll { $0.id == selectedID }
        selectedApplication = nil
    }

    private func removeCommand() {
        guard let selectedID = selectedCommand else { return }
        model.automation.commands.removeAll { $0.id == selectedID }
        selectedCommand = nil
    }

    private func chooseApplications() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        panel.begin { response in
            guard response == .OK else { return }
            model.addApplications(panel.urls)
        }
    }

    private func addCommand() {
        if model.addCommand(command) {
            command = ""
            commandError = nil
        } else {
            commandError = "Enter a command name or full path, without arguments."
        }
    }
}
