import Foundation

/// A built-in agent, covering its desktop and CLI variants. Settings turns detection on or off per product.
enum AgentProduct: String, Codable, CaseIterable, Identifiable {
    case codex, claudeCode, cursor, antigravity, openCode, pi, openClaw, hermes

    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        case .openCode: "OpenCode"
        case .antigravity: "Antigravity"
        case .pi: "Pi"
        case .openClaw: "OpenClaw"
        case .hermes: "Hermes Agent"
        }
    }

    /// Variants of the same product produce a single automatic match.
    var matchID: String { "agent:\(title)" }

    /// The commands its CLI installs. Cursor's generic "agent" alias is left out.
    var commandNames: [String] {
        switch self {
        case .codex: ["codex"]
        case .claudeCode: ["claude"]
        case .cursor: ["cursor-agent"]
        case .openCode: ["opencode"]
        case .antigravity: ["agy", "antigravity"]
        case .pi: ["pi"]
        case .openClaw: ["openclaw"]
        case .hermes: ["hermes"]
        }
    }

    /// Desktop apps to find by name as well as by bundle identifier.
    var applicationNames: [String] {
        switch self {
        case .cursor: ["Cursor.app"]
        case .antigravity: ["Antigravity.app", "Antigravity IDE.app"]
        case .openClaw: ["OpenClaw.app"]
        case .hermes: ["Hermes Agent.app"]
        case .codex, .claudeCode, .openCode, .pi: []
        }
    }
}

enum CodingAgent: String, Codable, CaseIterable, Identifiable {
    case codexDesktop, codexCLI, claudeDesktop, claudeCLI
    case cursorDesktop, cursorCLI, antigravityDesktop, antigravityCLI
    case opencodeDesktop, opencodeCLI, piCLI, openClaw, hermes

    var id: String { rawValue }

    var product: AgentProduct {
        switch self {
        case .codexDesktop, .codexCLI: .codex
        case .claudeDesktop, .claudeCLI: .claudeCode
        case .cursorDesktop, .cursorCLI: .cursor
        case .opencodeDesktop, .opencodeCLI: .openCode
        case .piCLI: .pi
        case .antigravityDesktop, .antigravityCLI: .antigravity
        case .openClaw: .openClaw
        case .hermes: .hermes
        }
    }

    /// The product name shown in the UI. Desktop and CLI variants share one name.
    var title: String { product.title }
    var matchID: String { product.matchID }

    var bundleIdentifiers: Set<String> {
        switch self {
        case .codexDesktop: ["com.openai.codex"]
        case .claudeDesktop: ["com.anthropic.claudefordesktop", "com.anthropic.Claude"]
        case .cursorDesktop: ["com.todesktop.230313mzl4w4u92"]
        case .opencodeDesktop: ["ai.opencode.desktop", "ai.opencode.desktop.dev"]
        case .antigravityDesktop: ["com.google.antigravity"]
        case .openClaw: ["ai.openclaw.mac"]
        case .hermes: ["com.nousresearch.hermes-bundled", "com.nousresearch.hermes"]
        case .codexCLI, .claudeCLI, .cursorCLI, .opencodeCLI, .piCLI, .antigravityCLI: []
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
        case .immediately: String(localized: "Immediately")
        case .thirtySeconds: String(localized: "After 30 seconds")
        case .oneMinute: String(localized: "After 1 minute")
        case .fiveMinutes: String(localized: "After 5 minutes")
        }
    }
}

struct AutomationConfiguration: Codable, Equatable {
    var appsEnabled = true
    var agentsEnabled = true
    var commandsEnabled = true
    var applications: [ApplicationRule] = []
    var commands: [CommandRule] = []
    /// Stored as exclusions so agents added in a later version are detected by default.
    var disabledAgents: Set<AgentProduct> = []
    var customAgents: [CustomAgentRule] = []
    var gracePeriod = AutomationGracePeriod.thirtySeconds

    var hasEnabledConditions: Bool { appsEnabled || agentsEnabled || commandsEnabled }
    var needsProcessScan: Bool { !enabledAgents.isEmpty || (commandsEnabled && commands.contains(where: \.isEnabled)) }

    /// The agents to look for, which is none while the group is off.
    var enabledAgents: Set<AgentProduct> { agentsEnabled ? Set(AgentProduct.allCases).subtracting(disabledAgents) : [] }
    var enabledCustomAgents: [CustomAgentRule] { agentsEnabled ? customAgents.filter(\.isEnabled) : [] }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appsEnabled, agentsEnabled, commandsEnabled, applications, commands, gracePeriod
        case disabledAgents, customAgents
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Existing installations monitored every group; preserve that behavior on upgrade.
        appsEnabled = try values.decodeIfPresent(Bool.self, forKey: .appsEnabled) ?? true
        agentsEnabled = try values.decodeIfPresent(Bool.self, forKey: .agentsEnabled) ?? true
        commandsEnabled = try values.decodeIfPresent(Bool.self, forKey: .commandsEnabled) ?? true
        applications = try values.decodeIfPresent([ApplicationRule].self, forKey: .applications) ?? []
        commands = try values.decodeIfPresent([CommandRule].self, forKey: .commands) ?? []
        // An agent this version doesn't know must not discard the other rules.
        disabledAgents = Set((try values.decodeIfPresent([String].self, forKey: .disabledAgents) ?? []).compactMap(AgentProduct.init(rawValue:)))
        customAgents = try values.decodeIfPresent([CustomAgentRule].self, forKey: .customAgents) ?? []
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
    /// The path it was run as, which can be a link or launcher with another name. macOS hides it for other users' processes.
    var launchPath: String?

    var executableName: String { (executablePath as NSString).lastPathComponent }
    private var launchName: String { ((launchPath ?? executablePath) as NSString).lastPathComponent }

    static func needsArguments(executableName name: String) -> Bool {
        interpreters.contains(name) || name.hasPrefix("python3.") ||
            ["codex", "codex-cli", "claude", "cursor-agent", "agent", "opencode", "pi"].contains(name)
    }

    // Framework builds of Python (Homebrew, Xcode, python.org) run as "Python" inside Python.app.
    private static let interpreters: Set<String> = ["node", "nodejs", "bun", "bun.exe", "deno", "python", "python3", "Python", "ruby", "perl", "bash", "zsh", "sh", "fish"]
    private static let shells: Set<String> = ["bash", "zsh", "sh", "fish"]

    /// Recognize interpreter entry points without matching prompts, flags, or environment variables.
    var scriptPath: String? {
        guard Self.interpreters.contains(executableName) || isPython else { return nil }
        if Self.shells.contains(executableName) { return shellScriptPath }
        if executableName == "deno" || executableName.hasPrefix("bun") { return runtimeScriptPath }
        guard let index = entryPointIndex, arguments[index - 1] != "-m" else { return nil }
        return arguments[index]
    }

    private var isPython: Bool { ["python", "python3", "Python"].contains(executableName) || executableName.hasPrefix("python3.") }

    /// The module in `python3 -m module`.
    private var moduleName: String? {
        guard isPython, let index = entryPointIndex, arguments[index - 1] == "-m" else { return nil }
        return arguments[index]
    }

    /// The position of the script, or of the module after Python's `-m`.
    private var entryPointIndex: Int? {
        let valueOptions: Set<String> = ["--require", "-r", "--import", "--loader", "--experimental-loader", "--conditions", "-C", "--inspect-port", "--title", "--max-old-space-size", "--watch-path", "-W", "-X"]
        let switches: Set<String> = ["--no-warnings", "--enable-source-maps", "--experimental-strip-types", "--use-system-ca", "--use-openssl-ca", "--use-bundled-ca", "--inspect", "--inspect-brk", "--inspect-wait", "--watch", "--watch-preserve-output", "--expose-gc", "--trace-warnings", "--trace-uncaught", "--preserve-symlinks", "-u", "-O", "-OO", "-B", "-E", "-I", "-i", "-s", "-S", "-v", "-x", "-n", "-l", "-f", "-w", "-T"]
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "-m", isPython { index += 1; break }
            // These arguments contain code, not an executable script path.
            if ["-c", "-e", "-p", "--eval", "--print", "-m"].contains(argument) { return nil }
            if argument == "--" { index += 1; break }
            if argument.hasPrefix("-") {
                if valueOptions.contains(argument) { index += 2; continue }
                guard switches.contains(argument) || (argument.hasPrefix("--") && argument.contains("=")) else { return nil }
                index += 1
                continue
            }
            break
        }
        return index < arguments.count && !arguments[index].isEmpty ? index : nil
    }

    /// Deno and Bun take a script directly or after `run`. Other bare words are their own subcommands.
    private var runtimeScriptPath: String? {
        let valueOptions: Set<String> = executableName == "deno"
            ? ["-c", "--config", "--import-map", "--cert", "--location", "--ext", "--seed", "-L", "--log-level", "--preload", "--import", "--require"]
            : ["-r", "--preload", "--require", "--import", "--cwd", "--port", "--conditions", "--title", "-F", "--filter", "-d", "--define", "-l", "--loader"]
        let switches: Set<String> = ["-A", "-P", "-q", "--quiet", "--watch", "--watch-hmr", "--hot", "--check", "--cached-only", "--reload", "-b", "--bun", "--smol", "--silent", "--if-present", "--inspect", "--inspect-brk", "--inspect-wait", "-R", "-W", "-N", "-E", "-S"]
        let switchPrefixes = ["--allow-", "--deny-", "--no-", "--unstable"]
        var hasRun = false
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "run", !hasRun { hasRun = true; index += 1; continue }
            if argument == "--" { index += 1; break }
            guard argument.hasPrefix("-") else { break }
            if valueOptions.contains(argument) { index += 2; continue }
            // Deno's -r reloads its cache. An unknown option may take a value, so what follows can't be trusted.
            guard switches.contains(argument) || (argument == "-r" && executableName == "deno") || argument.contains("=") && argument.hasPrefix("-") ||
                    switchPrefixes.contains(where: argument.hasPrefix) else { return nil }
            index += 1
        }
        guard index < arguments.count, !arguments[index].isEmpty else { return nil }
        let script = arguments[index]
        return hasRun || script.contains("/") || script.contains(".") ? script : nil
    }

    /// Shells combine single-letter options ("-eu", "-eo pipefail"), and "-e" doesn't take code as it does elsewhere.
    private var shellScriptPath: String? {
        let longValueOptions: Set<String> = ["--rcfile", "--init-file", "--init-command", "--features", "--profile"]
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" || argument == "-" { index += 1; break }
            guard argument.hasPrefix("-") || argument.hasPrefix("+") else { break }
            if argument.hasPrefix("--") {
                if argument == "--command" || argument.hasPrefix("--command=") { return nil }
                index += longValueOptions.contains(argument) ? 2 : 1
                continue
            }
            let options = argument.dropFirst()
            // Code or standard input, not a script file.
            if argument.hasPrefix("-"), options.contains("c") || options.contains("s") { return nil }
            let takesValue = options.contains("o") || options.contains(executableName == "fish" ? "C" : "O")
            index += takesValue ? 2 : 1
        }
        guard index < arguments.count, !arguments[index].isEmpty else { return nil }
        return arguments[index]
    }

    /// Apple's developer commands in /usr/bin, such as make, run the copy in Xcode or the Command Line Tools.
    private func isDeveloperTool(at path: String) -> Bool {
        path == "/usr/bin/\(launchName)" &&
            (executablePath.contains("/Contents/Developer/usr/bin/") ||
             executablePath.hasPrefix("/Library/Developer/CommandLineTools/usr/bin/")) &&
            FileManager.default.isExecutableFile(atPath: path)
    }

    /// npm replaces its arguments with a title such as "npm run build". Later words can name anything.
    /// npx becomes "npm exec" and can keep an agent's tools running all day, so that title doesn't count as npm.
    private var npmCommand: String? {
        guard executableName == "node", let title = arguments.first?.split(separator: " "), title.first == "npm" else { return nil }
        return title.dropFirst().first == "exec" ? "npx" : "npm"
    }

    /// The title leaves out npm's folder, so look for the copy beside its Node.
    private func isNpm(at canonicalPath: String) -> Bool {
        guard let npmCommand else { return false }
        let node = launchPath.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? executablePath
        let folder = (node as NSString).deletingLastPathComponent as NSString
        return Self.canonicalPath(folder.appendingPathComponent(npmCommand)) == canonicalPath
    }

    func matches(command: String) -> Bool {
        if command.hasPrefix("/") {
            let expected = Self.canonicalPath(command)
            if Self.canonicalPath(executablePath) == expected || isDeveloperTool(at: command) || isNpm(at: expected) { return true }
            guard let scriptPath else { return false }
            if scriptPath.hasPrefix("/") { return Self.canonicalPath(scriptPath) == expected }
            guard let workingDirectory else { return false }
            return Self.canonicalPath((workingDirectory as NSString).appendingPathComponent(scriptPath)) == expected
        }
        // A framework build's own executable is always "Python"; its first argument keeps the name that was run.
        if executableName == "Python", arguments.first.map({ ($0 as NSString).lastPathComponent == command }) == true { return true }
        return executableName == command || launchName == command || npmCommand == command || moduleName == command ||
            scriptPath.map { ($0 as NSString).lastPathComponent == command } == true
    }

    var codingAgent: CodingAgent? {
        let script = scriptPath
        let scriptName = script.map { ($0 as NSString).lastPathComponent }
        let codex = executableName == "codex" || executableName == "codex-cli" ||
            scriptName == "codex" || (scriptName == "codex.js" && script?.contains("/@openai/codex/") == true)
        let claude = executableName == "claude" || executablePath.contains("/.local/share/claude/versions/") || scriptName == "claude" ||
            (scriptName == "cli.js" && script?.contains("/@anthropic-ai/claude-code/") == true)
        if executableName == "Cursor", executablePath.contains("/Cursor.app/Contents/") { return .cursorDesktop }
        // Antigravity's agent runs in the app's bundled language server, which also runs its hooks.
        if ["Antigravity", "language_server"].contains(executableName),
           executablePath.contains("/Antigravity.app/Contents/") || executablePath.contains("/Antigravity IDE.app/Contents/") {
            return .antigravityDesktop
        }
        if (executableName == "antigravity" || executableName == "agy") && !executablePath.contains(".app/Contents/") {
            return .antigravityCLI
        }
        if executableName == "cursor-agent" ||
            (executableName == "agent" && executablePath.contains("/cursor-agent/")) ||
            (script?.contains("/cursor-agent/") == true && ["index.js", "cli.js"].contains(scriptName ?? "")) {
            return .cursorCLI
        }
        if executableName == "opencode" || executableName == "opencode-cli" ||
            (scriptName == "opencode" && (script?.contains("/opencode-ai/") == true || script?.contains("/@opencode/cli/") == true)) {
            return .opencodeCLI
        }
        // Pi renames its Node process to "pi", which also hides its script path.
        if executableName == "pi" || scriptName == "pi" || (["node", "bun"].contains(executableName) && arguments.first == "pi") ||
            (["cli.js", "pi"].contains(scriptName ?? "") &&
             (script?.contains("/@earendil-works/pi-coding-agent/") == true || script?.contains("/@mariozechner/pi-coding-agent/") == true)) {
            return .piCLI
        }
        // OpenClaw's commands rename their process as Pi does. Its Gateway keeps Node's or, inside its app, Bun's.
        if executableName == "openclaw" || scriptName == "openclaw" || scriptName == "openclaw.mjs" ||
            (["node", "bun"].contains(executableName) && arguments.first == "openclaw") ||
            script?.hasSuffix("/openclaw/dist/index.js") == true || script?.hasSuffix("/openclaw/dist/entry.js") == true {
            return .openClaw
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
        for agent in CodingAgent.allCases where configuration.enabledAgents.contains(agent.product) && activeAgents.contains(agent) &&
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
