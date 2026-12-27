import XCTest
@testable import CeylonCore

final class CustomAgentTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func run(_ script: String, timeout: TimeInterval = 5) -> CustomAgentResult {
        CustomAgentScript.runBlocking(script, timeout: timeout, directory: directory.appendingPathComponent("scripts"))
    }

    func testExitStatusReportsActivity() {
        XCTAssertEqual(run("#!/bin/sh\nexit 0\n"), .working)
        XCTAssertEqual(run("#!/bin/sh\nexit 1\n"), .idle)
        XCTAssertEqual(run("exit 1"), .idle, "A script without an interpreter line runs with sh.")
        XCTAssertEqual(run("#!/usr/bin/perl\nexit(1);"), .idle)
        XCTAssertEqual(run(CustomAgentScript.template), .idle, "The template must be a working example.")
    }

    func testErrorsAreNotMistakenForActivity() {
        XCTAssertEqual(run("#!/bin/sh\necho 'no session' >&2\nexit 3"), .failed("The script exited with status 3: no session"))
        XCTAssertEqual(run("exit 2"), .failed("The script exited with status 2."))
        XCTAssertEqual(run("kill -9 $$"), .failed("The script was stopped by signal 9."))
        guard case .failed(let missing) = run("ceylon-missing-command") else { return XCTFail("Expected an error.") }
        XCTAssertTrue(missing.contains("command not found") && !missing.contains(directory.path), missing)
        guard case .failed(let interpreter) = run("#!/missing/interpreter\n") else { return XCTFail("Expected an error.") }
        XCTAssertTrue(interpreter.contains("couldn’t start"), interpreter)
    }

    func testTimeoutStopsTheScriptAndItsCommands() throws {
        let pidFile = directory.appendingPathComponent("pid")
        let started = Date()
        XCTAssertEqual(run("sleep 30 &\necho $! > '\(pidFile.path)'\nwait", timeout: 0.5),
                       .failed("The script took longer than 0.5 seconds."))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        try assertExits(pidFile)
    }

    func testCommandsLeftRunningAreStopped() throws {
        let pidFile = directory.appendingPathComponent("pid")
        XCTAssertEqual(run("sleep 30 &\necho $! > '\(pidFile.path)'\nexit 0"), .working)
        try assertExits(pidFile)
    }

    func testLargeErrorOutputDoesNotBlockTheScript() {
        XCTAssertEqual(run("head -c 1000000 /dev/zero >&2\nexit 0"), .working)
    }

    func testScriptsStartInTheHomeFolderWithCommonToolPaths() {
        XCTAssertEqual(run("[ \"$(pwd -P)\" = \"$(cd ~ && pwd -P)\" ] || exit 2\ncase \":$PATH:\" in *:/opt/homebrew/bin:*) exit 0;; esac\nexit 3"), .working)
    }

    /// Terminals and coding agents export variables that are missing when Ceylon opens at login.
    func testScriptsGetTheSameVariablesWhoeverRunsThem() throws {
        let restoreSocket = export("SSH_AUTH_SOCK", "/tmp/ssh-agent")
        defer { restoreSocket() }
        let expected = try variables()
        XCTAssertEqual(Set(expected.keys), ["HOME", "LOGNAME", "PATH", "SHELL", "SSH_AUTH_SOCK", "TMPDIR", "USER"])
        XCTAssertTrue(expected["HOME"] == NSHomeDirectory())
        XCTAssertTrue(expected["SSH_AUTH_SOCK"] == "/tmp/ssh-agent")

        for name in ["CEYLON_TEST_VARIABLE", "HOME", "LANG", "LOGNAME", "PATH", "SHELL", "TMPDIR", "USER"] {
            let restore = export(name, "/tmp/exported")
            defer { restore() }
            let seen = try variables()
            // Names only, so a failure doesn't print anyone's keys.
            XCTAssertEqual(Set(seen.keys).union(expected.keys).filter { seen[$0] != expected[$0] }, [], "The caller's \(name) was passed on.")
        }
    }

    /// `pgrep` leaves out its own ancestors by default, which include an agent that tests its own script.
    func testExamplesFindTheAgentWhoeverRunsThem() throws {
        let name = "clnagent\(getpid())" // Short enough to be a whole process name.
        let agent = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(atPath: "/bin/bash", toPath: agent.path)
        let sessions = directory.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data().write(to: sessions.appendingPathComponent("session"))

        for (source, example) in try examples() {
            let script = example.replacingOccurrences(of: "~/.my-agent/sessions", with: "'\(sessions.path)'")
                .replacingOccurrences(of: "my-agent", with: name)
            XCTAssertTrue(script.contains(sessions.path) && script.contains(name), "\(source) has no example to test.")
            XCTAssertEqual(run(script), .idle, "\(source): the agent isn't open.")

            let file = directory.appendingPathComponent("example.sh")
            try Data(script.utf8).write(to: file)
            XCTAssertEqual(run("'\(agent.path)' -c '/bin/sh \"$0\"; exit $?' '\(file.path)'"), .working, "\(source): run by the agent.")

            let open = Process()
            open.executableURL = agent
            open.arguments = ["-c", "read line; exit 0"]
            open.standardInput = Pipe()
            try open.run()
            defer { open.terminate(); open.waitUntilExit() }
            XCTAssertEqual(run(script), .working, "\(source): run by Ceylon.")
        }
    }

    func testTheGuideAndSkillListEveryVariable() throws {
        let names = try variables().keys
        for path in Self.documents {
            let text = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertEqual(names.filter { !text.contains("`\($0)`") }, [], "Missing from \(path).")
        }
    }

    func testRulesRequireANameAndScript() {
        XCTAssertNil(CustomAgentRule.validated(name: "  ", script: "exit 0"))
        XCTAssertNil(CustomAgentRule.validated(name: "Aider", script: " \n"))
        let rule = CustomAgentRule.validated(name: " Aider\n", script: "#!/bin/sh\r\nexit 1\r\n")
        XCTAssertEqual(rule?.name, "Aider")
        XCTAssertEqual(rule?.script, "#!/bin/sh\nexit 1\n")
    }

    func testTestingAndSavingUseTheSameScript() throws {
        for script in [" \n", "", "exit 0\0"] {
            XCTAssertNil(CustomAgentRule.validatedScript(script))
            XCTAssertNil(CustomAgentRule.validated(name: "Test", script: script))
        }
        let script = "#!/bin/sh\r\nexit 0\r\n"
        let tested = try XCTUnwrap(CustomAgentRule.validatedScript(script))
        XCTAssertEqual(tested, CustomAgentRule.validated(name: "Test", script: script)?.script)
        XCTAssertEqual(run(tested), .working)
    }

    private func assertExits(_ pidFile: URL) throws {
        let text = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(Int32(text))
        let deadline = Date().addingTimeInterval(3)
        while kill(pid, 0) == 0, Date() < deadline { usleep(20_000) }
        XCTAssertNotEqual(kill(pid, 0), 0, "A command outlived its script.")
    }

    /// Never write unexpected names or values to disk or diagnostics, even if the runner regresses.
    private func variables() throws -> [String: String] {
        let file = directory.appendingPathComponent("variables")
        defer { try? FileManager.default.removeItem(at: file) }
        let probe = """
        #!/usr/bin/awk -f
        BEGIN {
            for (name in ENVIRON) {
                if (name !~ /^(HOME|USER|LOGNAME|PATH|SHELL|TMPDIR|SSH_AUTH_SOCK)$/) exit 2
            }
            for (name in ENVIRON) print name "=" ENVIRON[name] > "\(file.path)"
        }

        """
        guard run(probe) == .working else { throw CocoaError(.fileReadCorruptFile) }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        return Dictionary(lines.map { line in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Sets a variable in the test process, as a terminal would for a command. Returns a way to put it back.
    private func export(_ name: String, _ value: String) -> () -> Void {
        let previous = ProcessInfo.processInfo.environment[name]
        setenv(name, value, 1)
        return { if let previous { setenv(name, previous, 1) } else { unsetenv(name) } }
    }

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let documents = ["docs/guide.md", "Skills/ceylon-custom-agent/SKILL.md"]

    /// The example script from the editor, the guide, and the skill.
    private func examples() throws -> [String: String] {
        var examples = ["The editor": CustomAgentScript.template]
        for path in Self.documents {
            let text = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
            let block = try XCTUnwrap(text.firstMatch(of: #/#!/bin/sh\n(?s:.*?)(?=\n *```)/#), "\(path) has no example.")
            examples[path] = String(block.output)
        }
        return examples
    }
}

final class AgentSelectionTests: XCTestCase {
    func testTurningOffAnAgentCoversItsDesktopAndCLIVersions() {
        var config = AutomationConfiguration()
        let active: Set<CodingAgent> = [.codexDesktop, .codexCLI, .claudeCLI]
        func titles() -> [String] {
            AutomationMatcher.matches(configuration: config, applications: [], processes: [], activeAgents: active).map(\.title)
        }
        XCTAssertEqual(titles(), ["Codex", "Claude Code"])
        config.disabledAgents = [.codex]
        XCTAssertEqual(titles(), ["Claude Code"])
        config.agentsEnabled = false
        XCTAssertEqual(titles(), [])
    }

    func testProcessScansStopWhenNothingNeedsThem() {
        var config = AutomationConfiguration()
        config.customAgents = [CustomAgentRule(name: "Aider", script: "exit 0"),
                               CustomAgentRule(name: "Off", script: "exit 0", isEnabled: false)]
        XCTAssertTrue(config.needsProcessScan)
        config.disabledAgents = Set(AgentProduct.allCases)
        XCTAssertFalse(config.needsProcessScan)
        XCTAssertEqual(config.enabledCustomAgents.map(\.name), ["Aider"])
        config.agentsEnabled = false
        XCTAssertEqual(config.enabledCustomAgents, [])
    }

    func testSelectionPersistsAndOlderOrNewerSettingsLoad() throws {
        var config = AutomationConfiguration()
        config.disabledAgents = [.cursor, .pi]
        config.customAgents = [CustomAgentRule(name: "Aider", script: "exit 1")]
        XCTAssertEqual(try JSONDecoder().decode(AutomationConfiguration.self, from: JSONEncoder().encode(config)), config)

        let older = try JSONDecoder().decode(AutomationConfiguration.self, from: Data(#"{"agentsEnabled":true}"#.utf8))
        XCTAssertEqual(older.enabledAgents, Set(AgentProduct.allCases))
        let newer = try JSONDecoder().decode(AutomationConfiguration.self,
                                             from: Data(#"{"disabledAgents":["codex","future"],"commandsEnabled":false}"#.utf8))
        XCTAssertEqual(newer.disabledAgents, [.codex])
        XCTAssertFalse(newer.commandsEnabled)
    }

    func testAdaptersAreInstalledOnlyForSelectedAgents() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for folder in [".cursor", ".gemini/config"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let installer = AgentIntegrationInstaller(home: home, resources: home, executable: URL(fileURLWithPath: "/Applications/Ceylon.app"))
        try installer.install(for: [.antigravity, .codex])
        XCTAssertEqual(installer.installedTools, [.antigravity])
    }
}
