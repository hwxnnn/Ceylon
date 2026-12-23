import SwiftUI

struct MenuBarLabel: View {
    @ObservedObject var model: AwakeModel

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if model.showsLidWarning {
                    Image(systemName: "exclamationmark.triangle")
                } else {
                    Image(nsImage: model.isAwake ? MenuBarIcon.activeImage : MenuBarIcon.image)
                }
            }
            .opacity(model.isAwake ? 1 : 0.5)
            .accessibilityLabel(status)
            if model.showMenuBarCountdown, model.isAwake, !model.showsLidWarning, model.isManuallyAwake, let deadline = model.deadline {
                MenuBarCountdown(deadline: deadline)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        if model.showsLidWarning { return String(localized: "Keep lid open") }
        if let reason = model.pauseReason { return reason.title }
        return model.isAwake ? String(localized: "Ceylon, keeping awake") : "Ceylon"
    }
}

/// A `TimelineView` must not be used in a `MenuBarExtra` label: its menu bar host treats the
/// timeline's next update as immediate and re-renders without pause, freezing the main thread.
/// A task changes ordinary view state instead, each time the seconds left change.
private struct MenuBarCountdown: View {
    let deadline: Date
    @State private var now = Date()

    var body: some View {
        // A new deadline can arrive before the task restarts, when the saved time is out of date.
        let text = SessionDuration.countdown(to: deadline, at: max(now, Date()))
        Text(text)
            .monospacedDigit()
            .accessibilityLabel("\(text) remaining")
            .task(id: deadline) {
                while !Task.isCancelled {
                    now = Date()
                    let next = SessionDuration.lastTick(before: deadline, at: now).addingTimeInterval(1)
                    try? await Task.sleep(for: .seconds(max(0.01, next.timeIntervalSinceNow)), tolerance: .milliseconds(10))
                }
            }
    }
}
