import SwiftUI
import UniformTypeIdentifiers

struct SmartSettingsView: View {
    @ObservedObject var model: AwakeModel
    @State private var selectedApplication: UUID?
    @State private var selectedCommand: UUID?
    @State private var command = ""
    @State private var commandError: String?
    @State private var confirmingPlugin = false
    @State private var isAddingAgent = false
    @State private var editedAgent: CustomAgentRule?
    @State private var copiedPrompt: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
                if model.isPluginInstalled { agents } else { pluginNeeded }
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
                .help("In Auto Mode, the delay starts after the last rule stops matching.")
            }

            if let error = model.automaticMonitoringError {
                Text(error)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .onAppear { model.checkPlugin() }
        .task { await model.refreshRunningAgents() }
        .sheet(isPresented: $isAddingAgent) {
            CustomAgentEditor(agent: nil, onSave: model.saveCustomAgent)
        }
        .sheet(item: $editedAgent) { agent in
            CustomAgentEditor(agent: agent, onSave: model.saveCustomAgent) { model.removeCustomAgent(agent.id) }
        }
        .confirmationDialog("Install Agent Plugin", isPresented: $confirmingPlugin) {
            Button("Install") { model.installPlugin() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It will automatically install itself in supported agents on your Mac.\n\nYou may uninstall the plugin in the Advanced settings pane.")
        }
    }

    private var shownAgents: [AgentProduct] { AgentProduct.allCases.filter(model.installedAgents.contains) }

    private var agentGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 8) {
            ForEach(shownAgents) { product in
                Toggle(product.title, isOn: Binding(
                    get: { !model.automation.disabledAgents.contains(product) },
                    set: { enabled in
                        if enabled { model.automation.disabledAgents.remove(product) }
                        else { model.automation.disabledAgents.insert(product) }
                    }
                ))
            }
            ForEach($model.automation.customAgents) { $agent in
                HStack(spacing: 4) {
                    Toggle(isOn: $agent.isEnabled) {
                        Text(verbatim: agent.name)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Button { editedAgent = agent } label: {
                        if model.customAgentFailures[agent.id] != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                        } else {
                            Image(systemName: "pencil").foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Edit \(agent.name)")
                    .accessibilityHint(model.customAgentFailures[agent.id] ?? "")
                    .help(model.customAgentFailures[agent.id] ?? String(localized: "Edit \(agent.name)"))
                }
            }
        }
    }

    private var agents: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Keep awake when an agent is running", isOn: $model.automation.agentsEnabled)

            if !shownAgents.isEmpty || !model.automation.customAgents.isEmpty {
                agentGrid
                    .disabled(!model.automation.agentsEnabled)
            }

            if model.openClawPolicyBlocked {
                Label("OpenClaw blocks Ceylon. Allow and enable ceylon-activity in OpenClaw’s plugin settings to detect activity.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                Button("Add Custom Agent…") { isAddingAgent = true }
                    .help("Use a short script to tell Ceylon when another agent is working.")
                Button(action: copySkillPrompt) {
                    // Both labels take up space, so the button keeps its width.
                    ZStack {
                        Text("Copy Skill Prompt").opacity(copiedPrompt == nil ? 1 : 0)
                        Text("Copied").opacity(copiedPrompt == nil ? 0 : 1)
                    }
                }
                .accessibilityLabel(copiedPrompt == nil ? Text("Copy Skill Prompt") : Text("Copied"))
                .help("Paste it into an agent, such as Codex, to install a skill that writes custom agent scripts and adds them here.")
            }
            .disabled(!model.automation.agentsEnabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .help("Only active work keeps the Mac awake; idle chats don’t count. Built-in agents include their desktop and command-line versions.")
    }

    /// Takes the place of the agents until the plugin is installed. Their saved choices come back afterwards.
    private var pluginNeeded: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("The agent plugin is required to reliably detect running agents.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Install Plugin…") { confirmingPlugin = true }
                .buttonStyle(.borderedProminent)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    private func copySkillPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CustomAgentSkill.prompt, forType: .string)
        let copy = UUID()
        copiedPrompt = copy
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copiedPrompt == copy { copiedPrompt = nil }
        }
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
        panel.prompt = String(localized: "Add")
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
            commandError = String(localized: "Enter a command name or full path, without arguments.")
        }
    }
}
