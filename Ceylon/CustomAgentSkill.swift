import Foundation

/// A skill for coding agents, included in the app so it matches this version's commands.
enum CustomAgentSkill {
    static let folder = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/ceylon-custom-agent", isDirectory: true)

    static var prompt: String {
        String(localized: "Install the skill at “\(folder.path)” by copying that folder into your personal skills folder. Then ask me which agent Ceylon should detect, and use the skill to add it.")
    }
}
