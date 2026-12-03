import SwiftUI

struct MenuBarLabel: View {
    @ObservedObject var model: AwakeModel

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if model.waitingForLidProtection {
                    Image(systemName: "exclamationmark.triangle")
                } else {
                    Image(nsImage: model.isAwake ? MenuBarIcon.activeImage : MenuBarIcon.image)
                }
            }
            .opacity(model.isAwake ? 1 : 0.5)
            .accessibilityLabel(model.waitingForLidProtection ? "Keep lid open" : model.pauseReason?.title ?? (model.isAwake ? "Ceylon, keeping awake" : "Ceylon"))
            if model.showMenuBarCountdown, model.isAwake, !model.waitingForLidProtection, model.isManuallyAwake, let deadline = model.deadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(SessionDuration.countdown(to: deadline, at: context.date))
                        .monospacedDigit()
                        .accessibilityLabel("\(SessionDuration.countdown(to: deadline, at: context.date)) remaining")
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
