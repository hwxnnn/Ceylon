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

    func testRulesRequireANameAndScript() {
        XCTAssertNil(CustomAgentRule.validated(name: "  ", script: "exit 0"))
        XCTAssertNil(CustomAgentRule.validated(name: "Aider", script: " \n"))
        let rule = CustomAgentRule.validated(name: " Aider\n", script: "#!/bin/sh\r\nexit 1\r\n")
        XCTAssertEqual(rule?.name, "Aider")
        XCTAssertEqual(rule?.script, "#!/bin/sh\nexit 1\n")
    }

    private func assertExits(_ pidFile: URL) throws {
        let text = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(Int32(text))
        let deadline = Date().addingTimeInterval(3)
        while kill(pid, 0) == 0, Date() < deadline { usleep(20_000) }
        XCTAssertNotEqual(kill(pid, 0), 0, "A command outlived its script.")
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
