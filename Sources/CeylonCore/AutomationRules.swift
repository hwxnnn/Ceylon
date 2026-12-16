import Foundation

enum CodingAgent: String, Codable, CaseIterable, Identifiable {
    case codexDesktop, codexCLI, claudeDesktop, claudeCLI
    case cursorDesktop, cursorCLI, opencodeDesktop, opencodeCLI, piCLI

    var id: String { rawValue }

    /// The product name shown in the UI. Desktop and CLI variants share one name.
    var title: String {
        switch self {
        case .codexDesktop, .codexCLI: "Codex"
        case .claudeDesktop, .claudeCLI: "Claude Code"
        case .cursorDesktop, .cursorCLI: "Cursor"
        case .opencodeDesktop, .opencodeCLI: "OpenCode"
        case .piCLI: "Pi"
        }
    }

    /// Variants of the same product produce a single automatic match.
    var matchID: String { "agent:\(title)" }

    var bundleIdentifiers: Set<String> {
        switch self {
        case .codexDesktop: ["com.openai.codex"]
        case .claudeDesktop: ["com.anthropic.claudefordesktop", "com.anthropic.Claude"]
        case .cursorDesktop: ["com.todesktop.230313mzl4w4u92"]
        case .opencodeDesktop: ["ai.opencode.desktop", "ai.opencode.desktop.dev"]
        case .codexCLI, .claudeCLI, .cursorCLI, .opencodeCLI, .piCLI: []
        }
    }
}

struct ApplicationRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var bundleIdentifier: String
    var path: String
    var isEnabled = true
}

struct CommandRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var command: String
    var isEnabled = true

    static func validated(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("\0"),
              !value.contains(where: { $0.isNewline }) else { return nil }
        if value.hasPrefix("/") {
            // Paths may contain spaces. They are compared as data, never executed.
            guard !value.hasSuffix("/") else { return nil }
            return (value as NSString).standardizingPath
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._+-"))
        guard value.unicodeScalars.allSatisfy(allowed.contains), value != ".", value != ".." else { return nil }
        return value
    }
}

enum AutomationGracePeriod: Int, Codable, CaseIterable, Identifiable {
    case immediately = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .immediately: "Immediately"
        case .thirtySeconds: "After 30 seconds"
        case .oneMinute: "After 1 minute"
        case .fiveMinutes: "After 5 minutes"
        }
    }
}

struct AutomationConfiguration: Codable, Equatable {
    var appsEnabled = true
    var agentsEnabled = true
    var commandsEnabled = true
    var applications: [ApplicationRule] = []
    var commands: [CommandRule] = []
    var gracePeriod = AutomationGracePeriod.thirtySeconds

    var hasEnabledConditions: Bool { appsEnabled || agentsEnabled || commandsEnabled }
    var needsProcessScan: Bool { agentsEnabled || (commandsEnabled && commands.contains(where: \.isEnabled)) }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appsEnabled, agentsEnabled, commandsEnabled, applications, commands, gracePeriod
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Existing installations monitored every group; preserve that behavior on upgrade.
        appsEnabled = try values.decodeIfPresent(Bool.self, forKey: .appsEnabled) ?? true
        agentsEnabled = try values.decodeIfPresent(Bool.self, forKey: .agentsEnabled) ?? true
        commandsEnabled = try values.decodeIfPresent(Bool.self, forKey: .commandsEnabled) ?? true
        applications = try values.decodeIfPresent([ApplicationRule].self, forKey: .applications) ?? []
        commands = try values.decodeIfPresent([CommandRule].self, forKey: .commands) ?? []
        // A delay from a newer version must not discard the rest of the saved configuration.
        gracePeriod = (try? values.decode(AutomationGracePeriod.self, forKey: .gracePeriod)) ?? .thirtySeconds
    }
}

struct RunningApplicationInfo {
    var processID: Int32
    var bundleIdentifier: String
    var path: String
}

struct RunningProcessInfo {
    var id: Int32
    var parentID: Int32
    var executablePath: String
    var arguments: [String]
    var workingDirectory: String?

    var executableName: String { (executablePath as NSString).lastPathComponent }

    static func needsArguments(executableName name: String) -> Bool {
        interpreters.contains(name) || name.hasPrefix("python3.") ||
            ["codex", "codex-cli", "claude", "cursor-agent", "agent", "opencode", "pi"].contains(name)
    }

    private static let interpreters: Set<String> = ["node", "nodejs", "bun", "bun.exe", "deno", "python", "python3", "ruby", "perl", "bash", "zsh", "sh", "fish"]

    /// Recognize interpreter entry points without matching prompts, flags, or environment variables.
    var scriptPath: String? {
        guard Self.interpreters.contains(executableName) || executableName.hasPrefix("python3.") else { return nil }
        let shells: Set<String> = ["bash", "zsh", "sh", "fish"]
        let valueOptions: Set<String> = ["--require", "-r", "--import", "--loader", "--conditions", "--inspect-port", "--title", "--max-old-space-size", "-W", "-X"]
        let switches: Set<String> = ["--no-warnings", "--enable-source-maps", "--experimental-strip-types", "--inspect", "--inspect-brk", "-u", "-O", "-OO", "-B", "-E", "-I", "-i", "-s", "-S", "-v", "-x", "-n", "-l", "-f"]
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            // These arguments contain code or module names, not an executable script path.
            if ["-c", "-e", "-p", "--eval", "--print", "-m"].contains(argument) { return nil }
            if shells.contains(executableName), argument.hasPrefix("-"), !argument.hasPrefix("--"),
               argument.dropFirst().contains("c") { return nil }
            if argument == "--" { index += 1; break }
            if argument.hasPrefix("-") {
                if valueOptions.contains(argument) { index += 2; continue }
                guard switches.contains(argument) || (argument.hasPrefix("--") && argument.contains("=")) else { return nil }
                index += 1
                continue
            }
            break
        }
        guard index < arguments.count, !arguments[index].isEmpty else { return nil }
        return arguments[index]
    }

    func matches(command: String) -> Bool {
        if command.hasPrefix("/") {
            let expected = Self.canonicalPath(command)
            if Self.canonicalPath(executablePath) == expected { return true }
            guard let scriptPath else { return false }
            if scriptPath.hasPrefix("/") { return Self.canonicalPath(scriptPath) == expected }
            guard let workingDirectory else { return false }
            return Self.canonicalPath((workingDirectory as NSString).appendingPathComponent(scriptPath)) == expected
        }
        return executableName == command || scriptPath.map { ($0 as NSString).lastPathComponent == command } == true
    }

    var codingAgent: CodingAgent? {
        let script = scriptPath
        let scriptName = script.map { ($0 as NSString).lastPathComponent }
        let codex = executableName == "codex" || executableName == "codex-cli" ||
            scriptName == "codex" || (scriptName == "codex.js" && script?.contains("/@openai/codex/") == true)
        let claude = executableName == "claude" || executablePath.contains("/.local/share/claude/versions/") || scriptName == "claude" ||
            (scriptName == "cli.js" && script?.contains("/@anthropic-ai/claude-code/") == true)
        if executableName == "Cursor", executablePath.contains("/Cursor.app/Contents/") { return .cursorDesktop }
        if executableName == "cursor-agent" ||
            (executableName == "agent" && executablePath.contains("/cursor-agent/")) ||
            (script?.contains("/cursor-agent/") == true && ["index.js", "cli.js"].contains(scriptName ?? "")) {
            return .cursorCLI
        }
        if executableName == "opencode" || executableName == "opencode-cli" ||
            (scriptName == "opencode" && (script?.contains("/opencode-ai/") == true || script?.contains("/@opencode/cli/") == true)) {
            return .opencodeCLI
        }
        if executableName == "pi" ||
            (["cli.js", "pi"].contains(scriptName ?? "") &&
             (script?.contains("/@earendil-works/pi-coding-agent/") == true || script?.contains("/@mariozechner/pi-coding-agent/") == true)) {
            return .piCLI
        }
        guard codex || claude else { return nil }

        if codex {
            let entryPoint = script.flatMap { arguments.firstIndex(of: $0) } ?? 0
            let valuesAfterFlags: Set<String> = ["-c", "--config", "-m", "--model", "-p", "--profile", "-C", "--cd", "--sandbox", "--ask-for-approval", "-a", "--enable", "--disable", "--add-dir"]
            var index = entryPoint + 1
            while index < arguments.count {
                let argument = arguments[index]
                if valuesAfterFlags.contains(argument) { index += 2; continue }
                if argument.hasPrefix("-") { index += 1; continue }
                if ["app-server", "mcp-server"].contains(argument) { return nil }
                break
            }
        }
        return codex ? .codexCLI : .claudeCLI
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

struct AutomationMatch: Identifiable, Equatable {
    let id: String
    let title: String
    /// What matched, for diagnostics: an app's bundle identifier or a command's process.
    var detail: String?

    var logDescription: String { detail.map { "\(title) [\($0)]" } ?? title }
}

enum AutomationMatcher {
    static func matches(configuration: AutomationConfiguration,
                        applications: [RunningApplicationInfo],
                        processes: [RunningProcessInfo], activeAgents: Set<CodingAgent> = []) -> [AutomationMatch] {
        var matches: [AutomationMatch] = []
        let openBundles = Set(applications.map(\.bundleIdentifier))

        for rule in configuration.applications where configuration.appsEnabled && rule.isEnabled && openBundles.contains(rule.bundleIdentifier) {
            matches.append(AutomationMatch(id: "app:\(rule.id)", title: rule.name, detail: rule.bundleIdentifier))
        }
        var matchedAgents = Set<String>()
        for agent in CodingAgent.allCases where configuration.agentsEnabled && activeAgents.contains(agent) &&
            matchedAgents.insert(agent.matchID).inserted {
            matches.append(AutomationMatch(id: agent.matchID, title: agent.title))
        }

        for rule in configuration.commands where configuration.commandsEnabled && rule.isEnabled {
            guard let process = processes.first(where: { $0.matches(command: rule.command) }) else { continue }
            matches.append(AutomationMatch(id: "command:\(rule.id)", title: rule.command,
                                           detail: "pid \(process.id) \(process.executablePath), parent pid \(process.parentID)"))
        }
        return matches
    }

}
