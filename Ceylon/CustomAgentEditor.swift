import SwiftUI

/// Adds or edits a custom agent. Nothing is saved, and the script never runs, until the user asks.
struct CustomAgentEditor: View {
    private let original: CustomAgentRule?
    private var isNew: Bool { original == nil }
    @State private var conflict: CustomAgentRule?
    @State private var confirmingReplace = false
    let onSave: (CustomAgentRule, CustomAgentRule?) -> CustomAgentRule?
    let onDelete: () -> Void
    @State private var agent: CustomAgentRule
    @State private var result: CustomAgentResult?
    @State private var isTesting = false
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss

    init(agent: CustomAgentRule?, onSave: @escaping (CustomAgentRule, CustomAgentRule?) -> CustomAgentRule?, onDelete: @escaping () -> Void = {}) {
        original = agent
        self.onSave = onSave
        self.onDelete = onDelete
        _agent = State(initialValue: agent ?? CustomAgentRule(name: "", script: CustomAgentScript.template))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $agent.name, prompt: Text("Agent name"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .accessibilityLabel("Agent name")

            ScriptEditor(text: $agent.script)
                .frame(height: 220)

            HStack(alignment: .firstTextBaseline) {
                Button("Test", action: test)
                    .disabled(isTesting || validated == nil)
                    .help("Runs the script once, without saving it.")
                resultText
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if !isNew {
                    Button("Delete…", role: .destructive) { confirmingDelete = true }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save(against: original) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validated == nil || agent.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onChange(of: agent.script) { _, _ in result = nil }
        .alert("This script changed while you were editing it.", isPresented: $confirmingReplace, presenting: conflict) { latest in
            Button("Keep Latest Script") {
                agent.script = latest.script
                save(against: latest)
            }
            Button("Replace Script", role: .destructive) { save(against: latest) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Choose which script to save. Your name changes will be kept either way.")
        }
        .confirmationDialog("Delete this agent and its script?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                onDelete()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var resultText: some View {
        switch result {
        case _ where isTesting: Text("Running…").foregroundStyle(.secondary)
        case .working: Text("Working. Your Mac would stay awake.")
        case .idle: Text("Idle. Your Mac could sleep.")
        case .failed(let message): Text(message).foregroundStyle(.red)
        case nil: Text("Exit 0 means working, 1 means idle.").foregroundStyle(.secondary)
        }
    }

    /// The script can be tested before the agent has a name.
    private var validated: (name: String, script: String)? {
        CustomAgentRule.validated(name: agent.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Agent" : agent.name,
                                  script: agent.script)
    }

    private func test() {
        guard let script = validated?.script else { return }
        let source = agent.script
        isTesting = true
        Task {
            let outcome = await CustomAgentScript.run(script)
            isTesting = false
            // Editing while it ran makes the result out of date.
            result = agent.script == source ? outcome : nil
        }
    }

    private func save(against baseline: CustomAgentRule?) {
        guard let validated else { return }
        agent.name = validated.name
        agent.script = validated.script
        if let latest = onSave(agent, baseline) {
            conflict = latest
            confirmingReplace = true
        } else {
            dismiss()
        }
    }
}

/// A plain-text code editor. SwiftUI's `TextEditor` applies smart quotes and dashes, which break scripts.
private struct ScriptEditor: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.setAccessibilityLabel(String(localized: "Script"))
        view.string = text
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }
}
