import SwiftUI

struct AwakeMenu: View {
    static let panelWidth: CGFloat = 320
    private static let panelInset: CGFloat = 16
    private static let sessionHeight: CGFloat = 48
    /// Long match lists fade out here and scroll, leaving room before the Start/End button.
    private static let matchListWidth: CGFloat = 232
    private static let actionDiameter: CGFloat = 36

    @ObservedObject var model: AwakeModel
    @ObservedObject var updater: Updater
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPanelOpen = true
    private var durations: [SessionDuration] { [.automatic] + model.timerChoices + [.indefinitely] }
    /// Layout changes settle without overshoot so the panel reads as calm.
    private let settle = Animation.smooth(duration: 0.28)
    private let roll = Animation.smooth(duration: 0.32)
    /// The status line drifts to its new height more slowly than its characters roll.
    private let glide = Animation.smooth(duration: 0.6)
    /// Details wait for the status line to clear their space, and leave before it returns.
    private var detailTransition: AnyTransition {
        .asymmetric(insertion: .opacity.combined(with: .offset(y: 3)).animation(.smooth(duration: 0.4).delay(0.15)),
                    removal: .opacity.animation(.easeOut(duration: 0.15)))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            TimelineView(.periodic(from: clockStart, by: !isPanelOpen ? 86_400 : isCountingDown ? 1 : 60)) { clock in
                session(at: max(clock.date, .now))
            }
            durationControl
                .disabled(!model.hasActiveSession)
                .padding(.top, 12)
            if let error = model.errorMessage ?? updateError {
                Button {
                    updater.isReviewingFailure = model.errorMessage == nil && updateError != nil
                    showSettings()
                } label: {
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
        .disabled(model.isShuttingDown)
        .background(PanelFade(isPanelOpen: $isPanelOpen))
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private var updateError: String? {
        if case .failed(let message) = updater.state { return message }
        return nil
    }

    private var header: some View {
        HStack {
            Text("Ceylon")
                .font(.headline)
            Spacer()
            if case .installing = updater.state {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Updating…")
                    .help("Updating…")
            } else if let release = updater.available {
                UpdateButton(model: model, updater: updater, release: release, compact: true)
                    .controlSize(.small)
                    .help("Update Ceylon to \(release.version.description).")
            }
            Menu {
                Button("Settings…", systemImage: "gearshape", action: showSettings)
                    .keyboardShortcut(",", modifiers: [.command])
                Toggle("Show Remaining Time in Menu Bar", isOn: $model.showMenuBarCountdown)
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
        let attention = model.pauseReason != nil || model.showsLidWarning
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sessionTitle(at: now))
                    .font(.system(size: isCountingDown ? 23 : 19, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    // Status changes roll like the countdown's digits.
                    .contentTransition(.numericText(countsDown: isCountingDown))
                    .animation(reduceMotion || attention ? nil : roll, value: sessionTitle(at: now))
                    .accessibilityLabel(sessionAccessibilityLabel(at: now))
                    // Lets the stack below move the line without the roll's faster timing.
                    .geometryGroup()
                if showsMatchList {
                    MarqueeText(key: sessionDetail ?? "", animates: !reduceMotion && isPanelOpen) { matchList }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: Self.matchListWidth, alignment: .leading)
                        .accessibilityLabel(sessionDetail ?? "")
                        .transition(reduceMotion || attention ? .identity : detailTransition)
                } else if let detail = sessionDetail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(reduceMotion || attention ? nil : roll, value: detail)
                        .geometryGroup()
                        .transition(reduceMotion || attention ? .identity : detailTransition)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion || attention ? nil : glide, value: sessionDetail)

            Button {
                model.setAwake(!model.hasActiveSession)
            } label: {
                Image(systemName: model.hasActiveSession ? "stop.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    // The play triangle's visual center sits left of its bounds.
                    .offset(x: model.hasActiveSession ? 0 : 1)
                    .animation(reduceMotion ? nil : roll, value: model.hasActiveSession)
            }
            .buttonStyle(CircleButtonStyle(diameter: Self.actionDiameter))
            .keyboardShortcut("k", modifiers: [.command])
            .disabled(model.pauseReason != nil && !model.hasActiveSession)
            .accessibilityLabel(model.hasActiveSession ? "End session" : "Start session")
            .help(sessionActionHelp)
        }
        .frame(height: Self.sessionHeight)
    }

    private var durationControl: some View {
        Group {
            if #available(macOS 26, *) {
                GlassDurationPicker(selection: model.duration, options: durations, label: shortTitle(for:), onSelect: model.selectDuration)
                    .frame(height: 30)
            } else {
                DurationPicker(selection: model.duration, options: durations, label: shortTitle(for:), onSelect: model.selectDuration)
                    .frame(height: 24)
            }
        }
        .frame(width: Self.panelWidth - 2 * Self.panelInset)
        .help("Auto Mode keeps the Mac awake while a rule in Auto Mode settings matches.")
    }

    private var isCountingDown: Bool {
        model.isAwake && !model.showsLidWarning && model.isManuallyAwake && model.deadline != nil
    }

    /// Keeps the countdown in step with the one in the menu bar.
    private var clockStart: Date {
        guard isCountingDown, let deadline = model.deadline else { return .now }
        return SessionDuration.lastTick(before: deadline, at: .now)
    }

    private func sessionTitle(at now: Date) -> String {
        if let reason = model.pauseReason { return reason.title }
        if model.showsLidWarning { return String(localized: "Keep lid open") }
        if isCountingDown, let deadline = model.deadline {
            return SessionDuration.countdown(to: deadline, at: now)
        }
        if model.isWaitingForMatch { return String(localized: "Waiting") }
        return model.isAwake ? String(localized: "Awake") : String(localized: "Sleep allowed")
    }

    private var showsMatchList: Bool {
        model.isAutoSession && model.isAwake && !model.automaticMatches.isEmpty &&
            model.pauseReason == nil && !model.showsLidWarning
    }

    private var sessionDetail: String? {
        if let reason = model.pauseReason { return reason.detail }
        if model.showsLidWarning { return String(localized: "Lid protection isn’t ready") }
        if model.isWaitingForMatch { return nil }
        if model.isAutoSession { return automaticDetail }
        if model.isAwake && model.isManuallyAwake {
            if let deadline = model.deadline { return String(localized: "Awake until \(deadline.formatted(date: .omitted, time: .shortened))") }
            return String(localized: "Until you stop")
        }
        if model.isManuallyAwake { return String(localized: "Unable to keep awake") }
        return nil
    }

    private func sessionAccessibilityLabel(at now: Date) -> String {
        guard isCountingDown, let deadline = model.deadline else { return sessionTitle(at: now) }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        let remaining = formatter.string(from: TimeInterval(SessionDuration.secondsLeft(until: deadline, at: now))) ?? sessionTitle(at: now)
        return String(localized: "\(remaining) remaining")
    }

    private var automaticDetail: String {
        if showsMatchList {
            return orderedMatches.map(\.title).joined(separator: ", ")
        }
        return model.automationStatus
    }

    /// Agents, then commands, then apps, each in the order they matched.
    private var orderedMatches: [AutomationMatch] {
        let rank = { (match: AutomationMatch) in
            match.id.hasPrefix("agent:") ? 0 : match.id.hasPrefix("command:") ? 1 : 2
        }
        return model.automaticMatches.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// Everything keeping the Mac awake. Commands sit in a code box in the monospaced face.
    private var matchList: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(Array(orderedMatches.enumerated()), id: \.element.id) { index, match in
                if index > 0 { Text(verbatim: ", ") }
                if match.id.hasPrefix("command:") {
                    CodeBox(text: match.title)
                } else {
                    Text(verbatim: match.title)
                }
            }
        }
    }

    private var sessionActionHelp: String {
        if model.hasActiveSession { return String(localized: "End this session.") }
        if let reason = model.pauseReason { return reason.startHelp }
        if model.duration == .automatic { return String(localized: "Start Auto Mode and watch for matches to its rules.") }
        return String(localized: "Start with the saved duration (\(model.duration.title.lowercased())).")
    }

    /// Whole hours, or minutes, so every time fits its button.
    private func shortTitle(for duration: SessionDuration) -> String {
        if duration == .automatic { return String(localized: "Auto") }
        if duration == .indefinitely { return "∞" }
        let minutes = duration.rawValue / 60
        return minutes % 60 == 0 ? String(localized: "\(minutes / 60)h") : String(localized: "\(minutes)m")
    }

    private func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}

/// A Liquid Glass capsule with a pill that slides to the selected time, lifting into glass on the way. Pressing and
/// dragging moves the pill, as in the system's own segmented controls, and releasing chooses the time under it.
@available(macOS 26, *)
private struct GlassDurationPicker: View {
    let selection: SessionDuration
    let options: [SessionDuration]
    let label: (SessionDuration) -> String
    /// Also called when the selected time is pressed again.
    let onSelect: (SessionDuration) -> Void

    private static let inset: CGFloat = 3
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Press: Equatable {
        var option: SessionDuration
        /// Where the pointer is once it has moved, so the pill can follow it between times.
        var x: CGFloat?
    }

    @GestureState private var press: Press?
    @State private var isTravelling = false
    @State private var landing: Task<Void, Never>?

    /// Nothing stands out while the picker is off.
    private var highlighted: SessionDuration? { isEnabled ? press?.option ?? selection : nil }
    /// The pill turns to glass while it's held or moving, and lies flat otherwise.
    private var isLifted: Bool { isEnabled && !reduceMotion && (press != nil || isTravelling) }

    private func pillOffset(optionWidth: CGFloat) -> CGFloat {
        if let x = press?.x, !reduceMotion {
            return min(max(x - Self.inset - optionWidth / 2, 0), optionWidth * CGFloat(options.count - 1))
        }
        return optionWidth * CGFloat(options.firstIndex(of: press?.option ?? selection) ?? 0)
    }

    private func travel() {
        landing?.cancel()
        isTravelling = true
        landing = Task {
            try? await Task.sleep(for: .milliseconds(280))
            if !Task.isCancelled { isTravelling = false }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let width = (geometry.size.width - 2 * Self.inset) / CGFloat(options.count)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(isLifted ? 0.03 : press == nil ? 0.13 : 0.19))
                    // Under the labels, since glass over them would blur the text.
                    .glassEffect(isLifted ? .regular : .identity, in: .capsule)
                    .frame(width: width)
                    .scaleEffect(x: isLifted ? 1.14 : 1, y: isLifted ? 1.3 : 1)
                    .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.35), value: isLifted)
                    .offset(x: pillOffset(optionWidth: width))
                    .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.2), value: pillOffset(optionWidth: width))
                    .opacity(isEnabled ? 1 : 0)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isEnabled)
                HStack(spacing: 0) {
                    ForEach(options) { option in
                        ScalingLabel(text: label(option), selection: option == highlighted ? 1 : 0)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: highlighted)
                            .frame(width: width)
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .help(option.title)
                    }
                }
            }
            .padding(Self.inset)
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($press) { value, press, _ in
                    let hasMoved = press?.x != nil || abs(value.translation.width) > 3
                    press = option(at: value.location, in: geometry.size, optionWidth: width).map { Press(option: $0, x: hasMoved ? value.location.x : nil) }
                }
                .onEnded { value in
                    if let option = option(at: value.location, in: geometry.size, optionWidth: width) { onSelect(option) }
                })
        }
        .glassEffect(.regular.interactive(isEnabled), in: .capsule)
        .onChange(of: highlighted) { old, new in if old != nil, new != nil { travel() } }
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(.focusEffect, Capsule())
        .focusable(isEnabled, interactions: .activate)
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .onKeyPress(.space) { onSelect(selection); return .handled }
        .accessibilityRepresentation {
            Picker("Session duration", selection: Binding(get: { selection }, set: onSelect)) {
                ForEach(options) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    /// Nil once the pointer has clearly left the control, which cancels the press.
    private func option(at point: CGPoint, in size: CGSize, optionWidth: CGFloat) -> SessionDuration? {
        guard (-20...size.height + 20).contains(point.y), (-20...size.width + 20).contains(point.x) else { return nil }
        let index = Int(((point.x - Self.inset) / optionWidth).rounded(.down))
        return options[min(max(index, 0), options.count - 1)]
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let index = options.firstIndex(of: selection), options.indices.contains(index + step) else { return .handled }
        onSelect(options[index + step])
        return .handled
    }
}

/// Grows from a 12-point regular label to a 13-point semibold blue one. It's drawn at the larger size and scaled down, since
/// changing the font would swap the text partway.
private struct ScalingLabel: View, Animatable {
    let text: String
    /// From 0 (not selected) to 1 (selected).
    var selection: CGFloat

    var animatableData: CGFloat {
        get { selection }
        set { selection = newValue }
    }

    var body: some View {
        ZStack {
            // The weights overlap at full strength halfway, so the label never dims.
            Text(verbatim: text).fontWeight(.regular).opacity(min(1, 2 - 2 * selection))
            // Glass brightens the system blue in dark mode. The accent color stays too dark to read there.
            Text(verbatim: text).fontWeight(.semibold).foregroundStyle(.blue).opacity(min(1, 2 * selection))
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .scaleEffect((12 + selection) / 13)
    }
}

/// The picker before macOS 26. A native segmented control that takes its width from its frame and divides it equally.
///
/// SwiftUI's segmented `Picker` sizes every segment to the widest label, which is wider than the
/// panel, so the control alternated between squeezed and overflowing as the panel laid out.
private struct DurationPicker: NSViewRepresentable {
    let selection: SessionDuration
    let options: [SessionDuration]
    let label: (SessionDuration) -> String
    /// Also called when the selected segment is pressed again.
    let onSelect: (SessionDuration) -> Void

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = FrameSizedSegmentedControl()
        control.segmentCount = options.count
        control.trackingMode = .selectOne
        control.segmentDistribution = .fillEqually
        control.controlSize = .regular
        control.target = context.coordinator
        control.action = #selector(Coordinator.select(_:))
        control.setAccessibilityLabel(String(localized: "Session duration"))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        for (index, option) in options.enumerated() where control.label(forSegment: index) != label(option) {
            control.setLabel(label(option), forSegment: index)
            control.setToolTip(option.title, forSegment: index)
        }
        control.isEnabled = context.environment.isEnabled
        // Nothing stands out while the picker is off.
        control.selectedSegment = control.isEnabled ? options.firstIndex(of: selection) ?? -1 : -1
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
            parent.onSelect(parent.options[sender.selectedSegment])
        }
    }
}

/// Reports no intrinsic width so its label widths can't push it past its frame.
private final class FrameSizedSegmentedControl: NSSegmentedControl {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}

/// A round icon button with a fixed size, so swapping symbols never changes its shape.
private struct CircleButtonStyle: ButtonStyle {
    let diameter: CGFloat

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, diameter: diameter) }

    private struct Face: View {
        let configuration: Configuration
        let diameter: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .frame(width: diameter, height: diameter)
                .background { surface }
                // Keeps the symbol centered in the circle while the panel resizes around them.
                .geometryGroup()
                .contentShape(Circle())
                .contentShape(.focusEffect, Circle())
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { isHovered = $0 }
        }

        @ViewBuilder private var surface: some View {
            if #available(macOS 26, *) {
                Circle()
                    .fill(.primary.opacity(isEnabled && isHovered ? 0.06 : 0))
                    .glassEffect(.regular.interactive(isEnabled), in: .circle)
            } else {
                Circle().fill(.primary.opacity(fill))
            }
        }

        private var fill: Double {
            guard isEnabled else { return 0.08 }
            return configuration.isPressed ? 0.2 : isHovered ? 0.13 : 0.08
        }
    }
}

/// A command name set like inline code: monospaced, on a faint rounded box that doesn't change the line height.
private struct CodeBox: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(.callout, design: .monospaced))
            .padding(.horizontal, 4)
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(.quaternary)
                    .padding(.vertical, -1)
            }
    }
}

/// Single-line text that fades out at its trailing edge when it doesn't fit, and scrolls to reveal
/// the rest, like a long song title: it pauses, scrolls one full length, and loops seamlessly.
private struct MarqueeText<Content: View>: View {
    let key: String
    let animates: Bool
    @ViewBuilder let content: Content


    private static var gap: CGFloat { 28 }
    private static var fade: CGFloat { 16 }
    private static var speed: CGFloat { 28 }
    private static var pause: Duration { .seconds(2) }

    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var scrolling = false

    private var overflows: Bool { boxWidth > 0 && textWidth > boxWidth + 0.5 }

    var body: some View {
        line
            .hidden()
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .overlay(alignment: .leading) {
                HStack(spacing: Self.gap) {
                    line.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    if overflows && animates { line }
                }
                .offset(x: offset)
            }
            // Clip only sideways: inline boxes may extend past the line's top and bottom.
            .padding(.vertical, 3)
            .clipped()
            .mask { edgeFade }
            .padding(.vertical, -3)
            .task(id: Loop(key: key, text: textWidth, box: boxWidth, animates: animates)) { await scroll() }
    }

    private var line: some View {
        content.lineLimit(1).fixedSize()
    }

    @ViewBuilder private var edgeFade: some View {
        if overflows {
            let edge = min(0.5, Self.fade / boxWidth)
            LinearGradient(stops: [
                .init(color: scrolling ? .clear : .black, location: 0),
                .init(color: .black, location: edge),
                .init(color: .black, location: 1 - edge),
                .init(color: .clear, location: 1)
            ], startPoint: .leading, endPoint: .trailing)
        } else {
            Color.black
        }
    }

    private func scroll() async {
        reset()
        guard animates, overflows else { return }
        // At this offset the second copy sits exactly where the first began.
        let distance = textWidth + Self.gap
        let duration = Double(distance / Self.speed)
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { scrolling = true }
            withAnimation(.linear(duration: duration)) { offset = -distance }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            reset()
        }
    }

    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            offset = 0
            scrolling = false
        }
    }

    private struct Loop: Hashable {
        let key: String
        let text: CGFloat
        let box: CGFloat
        let animates: Bool
    }
}
