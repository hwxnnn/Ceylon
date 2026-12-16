import SwiftUI

struct AwakeMenu: View {
    static let panelWidth: CGFloat = 320
    private static let panelInset: CGFloat = 16
    private static let sessionHeight: CGFloat = 48

    @ObservedObject var model: AwakeModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let durations: [SessionDuration] = [.automatic, .fifteenMinutes, .thirtyMinutes, .oneHour, .twoHours, .indefinitely]
    private let dissolve = Animation.timingCurve(0.25, 0.10, 0.24, 1, duration: 0.20)
    /// Layout changes settle without overshoot so the panel reads as calm.
    private let settle = Animation.smooth(duration: 0.28)

    var body: some View {
        VStack(spacing: 0) {
            header
            TimelineView(.periodic(from: .now, by: isCountingDown ? 1 : 60)) { clock in
                session(at: clock.date)
            }
            if model.hasActiveSession && model.pauseReason == nil {
                durationControl
                    .padding(.top, 12)
                    // The panel resizes instantly, so the picker eases in and leaves at once.
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)),
                                            removal: .identity))
            }
            if let error = model.errorMessage {
                Button(action: showSettings) {
                    Label("Review issue…", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                }
                .buttonStyle(.link)
                .help(error)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, Self.panelInset)
        .padding(.bottom, 14)
        .frame(width: Self.panelWidth)
        .foregroundStyle(.primary)
        .animation(settle, value: model.hasActiveSession)
        .animation(settle, value: model.errorMessage)
        .background(PanelFade())
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Ceylon")
                .font(.headline)
            Spacer()
            Menu {
                Button("Settings…", systemImage: "gearshape", action: showSettings)
                    .keyboardShortcut(",", modifiers: [.command])
                Divider()
                Button("Quit Ceylon", systemImage: "power") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: [.command])
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 26, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.trailing, -5)
            .accessibilityLabel("More actions")
            .help("More actions")
        }
        .frame(height: 24)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .foregroundStyle(.secondary)
    }

    private func session(at now: Date) -> some View {
        let attention = model.pauseReason != nil || model.waitingForLidProtection
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sessionTitle(at: now))
                    .font(.system(size: isCountingDown ? 23 : 19, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .contentTransition(isCountingDown ? .numericText(countsDown: true) : .opacity)
                    .animation(reduceMotion || attention ? nil : isCountingDown ? .smooth(duration: 0.32) : dissolve,
                               value: sessionTitle(at: now))
                    .accessibilityLabel(sessionAccessibilityLabel(at: now))
                if let detail = sessionDetail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .transition(.opacity.combined(with: .offset(y: -3)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion || attention ? nil : dissolve, value: sessionDetail)

            Button {
                model.setAwake(!model.hasActiveSession)
            } label: {
                Label {
                    Text(model.hasActiveSession ? "End" : "Start")
                        .contentTransition(.opacity)
                } icon: {
                    Image(systemName: model.hasActiveSession ? "stop.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(minWidth: 58)
                .animation(reduceMotion ? nil : dissolve, value: model.hasActiveSession)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .keyboardShortcut("k", modifiers: [.command])
            .disabled(model.pauseReason != nil && !model.hasActiveSession)
            .accessibilityLabel(model.hasActiveSession ? "End session" : "Start session")
            .help(sessionActionHelp)
        }
        .frame(height: Self.sessionHeight)
    }

    private var durationControl: some View {
        DurationPicker(selection: $model.duration, options: durations, label: shortTitle(for:))
            .frame(width: Self.panelWidth - 2 * Self.panelInset, height: 24)
        .help("Auto keeps the Mac awake when a rule in Smart settings matches.")
    }

    private var isCountingDown: Bool {
        model.isAwake && !model.waitingForLidProtection && model.isManuallyAwake && model.deadline != nil
    }

    private func sessionTitle(at now: Date) -> String {
        if let reason = model.pauseReason { return reason.title }
        if model.waitingForLidProtection { return "Keep lid open" }
        if isCountingDown, let deadline = model.deadline {
            return SessionDuration.countdown(to: deadline, at: now)
        }
        return model.isAwake ? "Awake" : "Sleep allowed"
    }

    private var sessionDetail: String? {
        if let reason = model.pauseReason { return reason.detail(hasActiveSession: model.hasActiveSession) }
        if model.waitingForLidProtection { return "Waiting for lid protection" }
        if model.isAutoSession { return automaticDetail }
        if model.isAwake && model.isManuallyAwake {
            if let deadline = model.deadline { return "Awake until \(deadline.formatted(date: .omitted, time: .shortened))" }
            return "Until you stop"
        }
        if model.isManuallyAwake { return "Unable to keep awake" }
        return nil
    }

    private func sessionAccessibilityLabel(at now: Date) -> String {
        guard isCountingDown, let deadline = model.deadline else { return sessionTitle(at: now) }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        let remaining = formatter.string(from: max(0, ceil(deadline.timeIntervalSince(now)))) ?? sessionTitle(at: now)
        return "\(remaining) remaining"
    }

    private var automaticDetail: String {
        if model.isAwake, let first = model.automaticMatches.first {
            return model.automaticMatches.count == 1 ? first.title : "\(first.title) +\(model.automaticMatches.count - 1)"
        }
        return model.automationStatus
    }

    private var sessionActionHelp: String {
        if model.hasActiveSession { return "End this session." }
        if let reason = model.pauseReason { return reason.startHelp }
        if model.duration == .automatic { return "Start Auto and watch for matches in Smart settings." }
        return "Start with the saved duration (\(model.duration.title.lowercased()))."
    }

    private func shortTitle(for duration: SessionDuration) -> String {
        switch duration {
        case .automatic: "Auto"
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

/// A native segmented control that takes its width from its frame and divides it equally.
///
/// SwiftUI's segmented `Picker` sizes every segment to the widest label, which is wider than the
/// panel, so the control alternated between squeezed and overflowing as the panel laid out.
private struct DurationPicker: NSViewRepresentable {
    @Binding var selection: SessionDuration
    let options: [SessionDuration]
    let label: (SessionDuration) -> String

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = FrameSizedSegmentedControl()
        control.segmentCount = options.count
        control.trackingMode = .selectOne
        control.segmentDistribution = .fillEqually
        control.controlSize = .regular
        for (index, option) in options.enumerated() {
            control.setLabel(label(option), forSegment: index)
            control.setToolTip(option.title, forSegment: index)
        }
        control.target = context.coordinator
        control.action = #selector(Coordinator.select(_:))
        control.setAccessibilityLabel("Session duration")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.selectedSegment = options.firstIndex(of: selection) ?? -1
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 288, height: nsView.fittingSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: DurationPicker
        init(_ parent: DurationPicker) { self.parent = parent }

        @MainActor @objc func select(_ sender: NSSegmentedControl) {
            guard parent.options.indices.contains(sender.selectedSegment) else { return }
            parent.selection = parent.options[sender.selectedSegment]
        }
    }
}

/// Reports no intrinsic width so its label widths can't push it past its frame.
private final class FrameSizedSegmentedControl: NSSegmentedControl {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}
