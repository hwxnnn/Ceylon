import SwiftUI

struct AwakeMenu: View {
    static let panelWidth: CGFloat = 328

    @ObservedObject var model: AwakeModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textVisible = false

    private let durations: [SessionDuration] = [.fifteenMinutes, .thirtyMinutes, .oneHour, .twoHours, .indefinitely]

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 14)

            TimelineView(.periodic(from: .now, by: isCountingDown ? 1 : 60)) { context in
                sessionStatus(at: context.date)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            VStack(spacing: 10) {
                Picker("Session duration", selection: $model.duration) {
                    ForEach(durations) { duration in
                        Text(shortTitle(for: duration))
                            .opacity(textVisible ? 1 : 0)
                            .accessibilityLabel(duration.title)
                            .tag(duration)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
                .frame(maxWidth: .infinity)
                .help("Choose a session duration. Changing it restarts an active manual timer.")

                if let error = model.errorMessage {
                    Button(action: showSettings) {
                        Label("Review issue…", systemImage: "exclamationmark.triangle")
                            .opacity(textVisible ? 1 : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                    .help(error)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.errorMessage)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)

            Divider().padding(.horizontal, 20)

            automaticControl
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: Self.panelWidth)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: textVisible)
        .onAppear { textVisible = true }
        .onDisappear { textVisible = false }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Ceylon")
                .opacity(textVisible ? 1 : 0)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button("Settings…", systemImage: "gearshape", action: showSettings)
                    .keyboardShortcut(",", modifiers: [.command])
                Divider()
                Button("Quit Ceylon", systemImage: "power") {
                    Task {
                        await model.shutdown()
                        NSApp.terminate(nil)
                    }
                }
                .keyboardShortcut("q", modifiers: [.command])
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More actions")
            .help("More actions")
        }
        .font(.system(size: 14))
    }

    private func sessionStatus(at now: Date) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(sessionTitle(at: now))
                    .font(.system(size: isCountingDown ? 34 : 26, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(isCountingDown ? .numericText(countsDown: true) : .opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25),
                               value: sessionTitle(at: now))
                    .opacity(textVisible ? 1 : 0)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel(sessionAccessibilityLabel(at: now))
                if let detail = sessionDetail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: detail)
                        .opacity(textVisible ? 1 : 0)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: sessionDetail)

            Button {
                model.setAwake(!model.isManuallyAwake)
            } label: {
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: sessionProgress(at: now))
                        .stroke(model.pauseReason != nil ? Color.orange : Color.accentColor,
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: model.isManuallyAwake ? "stop.fill" : "play.fill")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(model.isManuallyAwake ? Color.accentColor : Color.primary)
                }
                .frame(width: 60, height: 60)
                .contentShape(.circle)
            }
            .buttonStyle(SessionCircleStyle())
            .keyboardShortcut("k", modifiers: [.command])
            .disabled(model.pauseReason != nil && !model.isManuallyAwake)
            .accessibilityLabel(model.isManuallyAwake ? "End session" : "Start session")
            .accessibilityHint(sessionActionHelp)
            .help(sessionActionHelp)
        }
        .frame(height: 72)
    }

    private var automaticControl: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Toggle(isOn: $model.automation.isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatic Awake")
                        .opacity(textVisible ? 1 : 0)
                    if model.automation.isEnabled, let detail = automaticDetail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .contentTransition(.opacity)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: detail)
                            .opacity(textVisible ? 1 : 0)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: automaticDetail)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("Automatic Awake")
            .help(automaticDetail ?? "Keep awake when your automatic rules match.")
        }
        .frame(minHeight: 36)
    }

    private var isCountingDown: Bool {
        model.isAwake && model.isManuallyAwake && model.deadline != nil
    }

    private func sessionTitle(at now: Date) -> String {
        if let reason = model.pauseReason { return reason.title }
        if isCountingDown, let deadline = model.deadline {
            return SessionDuration.countdown(to: deadline, at: now)
        }
        return model.isAwake ? "Awake" : "Sleep allowed"
    }

    private var sessionDetail: String? {
        if let reason = model.pauseReason { return reason.detail }
        if model.isAwake && model.isManuallyAwake {
            if let deadline = model.deadline { return "Awake until \(deadline.formatted(date: .omitted, time: .shortened))" }
            return "Until you stop"
        }
        if model.isAwake && model.isAutomaticallyAwake { return "Automatic session" }
        return nil
    }

    private func sessionProgress(at now: Date) -> CGFloat {
        if model.pauseReason != nil { return 0 }
        if isCountingDown, let deadline = model.deadline, model.duration.rawValue > 0 {
            return CGFloat(min(1, max(0, deadline.timeIntervalSince(now) / Double(model.duration.rawValue))))
        }
        return model.isAwake ? 1 : 0
    }

    private func sessionAccessibilityLabel(at now: Date) -> String {
        guard isCountingDown, let deadline = model.deadline else { return sessionTitle(at: now) }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        let remaining = formatter.string(from: max(0, ceil(deadline.timeIntervalSince(now)))) ?? sessionTitle(at: now)
        return "\(remaining) remaining"
    }

    private var automaticDetail: String? {
        guard model.automation.isEnabled else { return nil }
        if let reason = model.pauseReason { return reason.automaticDetail }
        if let first = model.automaticMatches.first {
            return model.automaticMatches.count == 1 ? first.title : "\(first.title) +\(model.automaticMatches.count - 1)"
        }
        if model.automaticMonitoringError != nil || !model.automation.hasEnabledConditions || model.isAutomaticallyAwake {
            return model.automationStatus
        }
        return nil
    }

    private var sessionActionHelp: String {
        if model.isManuallyAwake { return "End this manual session. Automatic keep-awake continues independently." }
        if let reason = model.pauseReason { return reason.startHelp }
        return "Keep awake for the selected duration."
    }

    private func shortTitle(for duration: SessionDuration) -> String {
        switch duration {
        case .fifteenMinutes: "15m"
        case .thirtyMinutes: "30m"
        case .oneHour: "1h"
        case .twoHours: "2h"
        case .indefinitely: "∞"
        }
    }

    private func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}

private struct SessionCircleStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle().fill(.primary.opacity(configuration.isPressed ? 0.12 : 0.04))
            }
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.95 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
