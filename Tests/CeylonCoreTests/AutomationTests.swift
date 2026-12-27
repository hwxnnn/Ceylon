import XCTest
@testable import CeylonCore

final class AutomationTests: XCTestCase {
    private let now = ContinuousClock.now

    private func process(_ path: String, arguments: [String] = [], id: Int32 = 20, parent: Int32 = 1) -> RunningProcessInfo {
        RunningProcessInfo(id: id, parentID: parent, executablePath: path, arguments: arguments)
    }

    /// A process that has just started may still be replacing itself, as /bin/sh does, and has no readable arguments until then.
    private func capture(_ child: Process) throws -> RunningProcessInfo {
        let deadline = Date().addingTimeInterval(2)
        while true {
            let found = try ProcessSnapshot.capture().first { $0.id == child.processIdentifier }
            if let found, !found.arguments.isEmpty || Date() > deadline { return found }
            if Date() > deadline { return try XCTUnwrap(found) }
            usleep(5_000)
        }
    }

    func testAppsMatchByBundleIdentifierAndRespectDisabledRules() {
        var config = AutomationConfiguration()
        let rule = ApplicationRule(name: "Downloads", bundleIdentifier: "test.downloads", path: "/old/Downloads.app")
        config.applications = [rule]
        let apps = [RunningApplicationInfo(processID: 10, bundleIdentifier: "test.downloads", path: "/new/Downloads.app")]
        XCTAssertEqual(AutomationMatcher.matches(configuration: config, applications: apps, processes: []).map(\.title), ["Downloads"])
        config.applications[0].isEnabled = false
        XCTAssertTrue(AutomationMatcher.matches(configuration: config, applications: apps, processes: []).isEmpty)
    }

    func testExactExecutableNamesAndPathsDoNotMatchArgumentsOrSubstrings() {
        let download = process("/opt/homebrew/bin/wget", arguments: ["wget", "https://example.test"])
        XCTAssertTrue(download.matches(command: "wget"))
        XCTAssertTrue(download.matches(command: "/opt/homebrew/bin/wget"))
        XCTAssertFalse(download.matches(command: "get"))
        XCTAssertFalse(download.matches(command: "/usr/bin/wget"))
        XCTAssertFalse(process("/bin/echo", arguments: ["echo", "wget"]).matches(command: "wget"))
        XCTAssertFalse(process("/bin/zsh", arguments: ["zsh", "-lc", "wget"]).matches(command: "wget"))
        XCTAssertFalse(process("/usr/bin/node", arguments: ["node", "-e", "wget"]).matches(command: "wget"))
        XCTAssertFalse(process("/usr/bin/node", arguments: ["node", "-pe", "wget"]).matches(command: "wget"))
        XCTAssertFalse(process("/usr/bin/node", arguments: ["node", "--title", "wget", "/tmp/other.js"]).matches(command: "wget"))
    }

    func testNativeAndNpmCodingAgentsAreRecognized() {
        XCTAssertEqual(process("/opt/bin/codex", arguments: ["codex"]).codingAgent, .codexCLI)
        XCTAssertEqual(process("/Users/me/.local/bin/claude", arguments: ["claude"]).codingAgent, .claudeCLI)
        XCTAssertEqual(process("/Users/me/.local/share/claude/versions/2.1.310", arguments: ["claude"]).codingAgent, .claudeCLI)
        XCTAssertEqual(process("/usr/bin/node", arguments: ["node", "/npm/@openai/codex/bin/codex.js"]).codingAgent, .codexCLI)
        XCTAssertEqual(process("/usr/bin/node", arguments: ["node", "/npm/@anthropic-ai/claude-code/cli.js"]).codingAgent, .claudeCLI)
        XCTAssertNil(process("/usr/bin/node", arguments: ["node", "/another/package/cli.js", "claude"]).codingAgent)
    }

    func testAppServersAndDesktopChildProcessesDoNotCountAsCLI() {
        XCTAssertNil(process("/opt/bin/codex", arguments: ["codex", "-c", "key=value", "app-server"]).codingAgent)
        XCTAssertEqual(process("/opt/bin/codex", arguments: ["codex", "exec", "app-server"]).codingAgent, .codexCLI)
        let config = AutomationConfiguration()
        let apps = [RunningApplicationInfo(processID: 10, bundleIdentifier: "com.openai.codex", path: "/Applications/Codex.app")]
        let processes = [
            process("/Applications/Codex.app/Contents/Resources/codex", id: 11, parent: 10),
            process("/bin/helper", id: 12, parent: 10),
            process("/opt/bin/codex", id: 13, parent: 12)
        ]
        XCTAssertTrue(AutomationMatcher.matches(configuration: config, applications: apps, processes: processes).isEmpty)
        let terminalCLI = process("/opt/bin/codex", id: 25)
        XCTAssertEqual(AutomationMatcher.matches(configuration: config, applications: apps, processes: processes + [terminalCLI], activeAgents: [.codexCLI]).map(\.title), [CodingAgent.codexCLI.title])
    }

    func testAllSupportedAgentsAlwaysMatchAlongsideOtherConditions() {
        var config = AutomationConfiguration()
        config.commands = [CommandRule(command: "wget")]
        let apps = [
            RunningApplicationInfo(processID: 10, bundleIdentifier: "com.openai.codex", path: "/Applications/Codex.app"),
            RunningApplicationInfo(processID: 11, bundleIdentifier: "com.anthropic.claudefordesktop", path: "/Applications/Claude.app")
        ]
        let processes = [process("/opt/bin/codex", id: 21), process("/opt/bin/claude", id: 22), process("/usr/bin/wget", id: 23)]
        let matches = AutomationMatcher.matches(configuration: config, applications: apps, processes: processes, activeAgents: Set(CodingAgent.allCases))
        XCTAssertEqual(Set(matches.map(\.title)), ["Codex", "Claude Code", "Cursor", "OpenCode", "Antigravity", "Pi", "OpenClaw", "Hermes Agent", "wget"])
    }

    func testDesktopAndCLIVariantsShareOneMatchWithoutAVariantLabel() {
        let config = AutomationConfiguration()
        let matches = AutomationMatcher.matches(configuration: config, applications: [], processes: [],
                                                activeAgents: [.codexDesktop, .codexCLI, .claudeCLI])
        XCTAssertEqual(matches.map(\.title), ["Codex", "Claude Code"])
        XCTAssertEqual(Set(matches.map(\.id)).count, 2)
    }

    func testCommandValidationRejectsArgumentsAndAcceptsPathsWithSpaces() {
        XCTAssertEqual(CommandRule.validated(" wget "), "wget")
        XCTAssertEqual(CommandRule.validated("/Applications/My Tools/wget"), "/Applications/My Tools/wget")
        for invalid in ["", "wget example.test", "wget;true", "$(wget)", "*wget*", "../wget", "/bin/wget\nfoo"] {
            XCTAssertNil(CommandRule.validated(invalid), invalid)
        }
    }

    func testPreferencesRoundTripPreservesDisabledRules() throws {
        var config = AutomationConfiguration()
        config.appsEnabled = false
        config.agentsEnabled = false
        config.commandsEnabled = false
        config.commands = [CommandRule(command: "wget", isEnabled: false)]
        config.applications = [ApplicationRule(name: "Editor", bundleIdentifier: "test.editor", path: "/Applications/Editor.app")]
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(AutomationConfiguration.self, from: data), config)
    }

    func testCategoryTogglesSuppressOnlyTheirOwnMatchesAndPreserveRules() {
        var config = AutomationConfiguration()
        config.applications = [ApplicationRule(name: "Editor", bundleIdentifier: "test.editor", path: "/Applications/Editor.app")]
        config.commands = [CommandRule(command: "wget")]
        let apps = [RunningApplicationInfo(processID: 10, bundleIdentifier: "test.editor", path: "/Applications/Editor.app")]
        let processes = [process("/opt/bin/wget")]
        let titles: Set<String> = ["Editor", CodingAgent.codexCLI.title, "wget"]
        let categories: [(WritableKeyPath<AutomationConfiguration, Bool>, String)] = [
            (\.appsEnabled, "Editor"), (\.agentsEnabled, CodingAgent.codexCLI.title), (\.commandsEnabled, "wget")
        ]
        for (key, title) in categories {
            var disabled = config
            disabled[keyPath: key] = false
            let matches = AutomationMatcher.matches(configuration: disabled, applications: apps,
                                                      processes: processes, activeAgents: [.codexCLI])
            XCTAssertEqual(Set(matches.map(\.title)), titles.subtracting([title]))
            XCTAssertEqual(disabled.applications, config.applications)
            XCTAssertEqual(disabled.commands, config.commands)
        }
    }

    func testDisabledGroupsDoNotRequestProcessOrAgentScanning() {
        var config = AutomationConfiguration()
        config.agentsEnabled = false
        config.commands = [CommandRule(command: "wget")]
        XCTAssertTrue(config.needsProcessScan)
        config.commandsEnabled = false
        XCTAssertFalse(config.needsProcessScan)
        XCTAssertTrue(config.hasEnabledConditions) // Apps can still match without a process scan.
        config.appsEnabled = false
        XCTAssertFalse(config.hasEnabledConditions)
        XCTAssertTrue(AutomationMatcher.matches(configuration: config, applications: [],
                                                processes: [process("/opt/bin/wget")],
                                                activeAgents: Set(CodingAgent.allCases)).isEmpty)
        config.agentsEnabled = true
        XCTAssertTrue(config.needsProcessScan)
    }

    func testLegacyPreferencesEnableAllGroupsWithoutLosingRules() throws {
        var config = AutomationConfiguration()
        config.applications = [ApplicationRule(name: "Editor", bundleIdentifier: "test.editor", path: "/Applications/Editor.app")]
        config.commands = [CommandRule(command: "wget", isEnabled: false)]
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        legacy["isEnabled"] = true
        for field in ["appsEnabled", "agentsEnabled", "commandsEnabled"] { legacy.removeValue(forKey: field) }
        let decoded = try JSONDecoder().decode(AutomationConfiguration.self,
                                               from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded, config)
    }

    func testLegacyAgentSelectionsDoNotRestrictMonitoring() throws {
        var config = AutomationConfiguration()
        config.gracePeriod = .fiveMinutes
        config.commands = [CommandRule(command: "wget", isEnabled: false)]
        config.applications = [ApplicationRule(name: "Editor", bundleIdentifier: "test.editor", path: "/Applications/Editor.app")]
        let data = try JSONEncoder().encode(config)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for selected in [[], ["claudeCLI"]] {
            legacy["agents"] = selected
            let migrated = try JSONDecoder().decode(AutomationConfiguration.self,
                                                    from: JSONSerialization.data(withJSONObject: legacy))
            XCTAssertEqual(migrated, config)
            let matches = AutomationMatcher.matches(configuration: migrated, applications: [], processes: [],
                                                      activeAgents: Set(CodingAgent.allCases))
            XCTAssertEqual(Set(matches.map(\.title)), Set(CodingAgent.allCases.map(\.title)))
        }
    }

    func testPreferencesStoreConditionsWithoutSessionState() throws {
        let data = try JSONEncoder().encode(AutomationConfiguration())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["agents"])
        XCTAssertNil(object["isEnabled"])
    }

    func testUnrecognizedGracePeriodPreservesValidPreferences() throws {
        var config = AutomationConfiguration()
        config.agentsEnabled = false
        config.commandsEnabled = false
        config.applications = [ApplicationRule(name: "Editor", bundleIdentifier: "test.editor", path: "/Applications/Editor.app")]
        var settings = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        for unknown: Any in [120, "longer", NSNull()] {
            settings["gracePeriod"] = unknown
            let data = try JSONSerialization.data(withJSONObject: settings)
            XCTAssertEqual(try JSONDecoder().decode(AutomationConfiguration.self, from: data), config)
        }
    }

    func testGracePeriodDoesNotExtendOnEachPollAndNewMatchCancelsExpiry() {
        var state = KeepAwakeSession()
        state.setDuration(.automatic, now: now)
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .thirtySeconds, now: now)
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .thirtySeconds, now: now + .seconds(10))
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .thirtySeconds, now: now + .seconds(20))
        XCTAssertTrue(state.isAwake(at: now + .seconds(39)))
        XCTAssertFalse(state.isAwake(at: now + .seconds(40)))
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .thirtySeconds, now: now + .seconds(35))
        XCTAssertNil(state.automaticDeadline)
        XCTAssertTrue(state.isAwake(at: now + .seconds(100)))
    }

    func testAutoStaysArmedBetweenMatchesAndUntilEnded() {
        var state = KeepAwakeSession()
        state.setDuration(.automatic, now: now)
        XCTAssertNil(state.manualDeadline)
        XCTAssertFalse(state.isAwake(at: now))
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .immediately, now: now)
        XCTAssertTrue(state.isAwake(at: now))
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .immediately, now: now)
        XCTAssertTrue(state.isAutomatic)
        XCTAssertFalse(state.isAwake(at: now))
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .immediately, now: now)
        XCTAssertTrue(state.isAwake(at: now))
        state.setDuration(nil, now: now)
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .immediately, now: now)
        XCTAssertNil(state.duration)
        XCTAssertFalse(state.isAwake(at: now))
    }

    func testChangingDurationReplacesTheCurrentMode() {
        var state = KeepAwakeSession()
        state.setDuration(.fifteenMinutes, now: now)
        XCTAssertEqual(state.manualDeadline, now + .seconds(900))
        state.setDuration(.automatic, now: now)
        XCTAssertNil(state.manualDeadline)
        XCTAssertFalse(state.isAwake(at: now))
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .immediately, now: now)
        state.setDuration(.fifteenMinutes, now: now)
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .immediately, now: now)
        XCTAssertTrue(state.isAwake(at: now))
        XCTAssertFalse(state.isAwake(at: now + .seconds(900)))
    }

    func testDisablingAllConditionsCancelsGraceAndChangingGraceTakesEffect() {
        var state = KeepAwakeSession()
        state.setDuration(.automatic, now: now)
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .fiveMinutes, now: now)
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: now)
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .immediately, now: now + .seconds(1))
        XCTAssertFalse(state.isAwake(at: now + .seconds(1)))
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .fiveMinutes, now: now)
        state.updateAutomatic(hasMatch: false, enabled: false, grace: .fiveMinutes, now: now)
        XCTAssertFalse(state.isAwake(at: now))
    }

    func testIncreasingDelayCannotReviveAReleasedHold() {
        for grace in [AutomationGracePeriod.immediately, .thirtySeconds] {
            var state = KeepAwakeSession()
            state.setDuration(.automatic, now: now)
            state.updateAutomatic(hasMatch: true, enabled: true, grace: grace, now: now)
            state.updateAutomatic(hasMatch: false, enabled: true, grace: grace, now: now)
            let released = now + .seconds(grace.rawValue)
            XCTAssertFalse(state.isAwake(at: released))
            state.updateAutomatic(hasMatch: false, enabled: true, grace: .fiveMinutes, now: released)
            XCTAssertNil(state.automaticDeadline)
            XCTAssertFalse(state.isAwake(at: released))
        }
    }

    func testIncreasingPendingDelayKeepsTheOriginalEndOfActivity() {
        var state = KeepAwakeSession()
        state.setDuration(.automatic, now: now)
        state.updateAutomatic(hasMatch: true, enabled: true, grace: .thirtySeconds, now: now)
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .thirtySeconds, now: now)
        state.updateAutomatic(hasMatch: false, enabled: true, grace: .oneMinute, now: now + .seconds(10))
        XCTAssertEqual(state.automaticDeadline, now + .seconds(60))
    }

    func testKernelArgumentDecoderStopsBeforeEnvironment() {
        var count: Int32 = 3
        var data = Data(bytes: &count, count: MemoryLayout<Int32>.size)
        data.append(Data("/usr/bin/node\0\0node\0/path/script.js\0\0SECRET=do-not-read\0".utf8))
        XCTAssertEqual(ProcessSnapshot.decodeArguments(data), ["node", "/path/script.js", ""])
        XCTAssertEqual(ProcessSnapshot.decodeArguments(Data()), [])
    }

    func testLiveProcessAppearsAndDisappears() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("ceylon-test-download")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }

        let running = try ProcessSnapshot.capture()
        let captured = try XCTUnwrap(running.first { $0.id == child.processIdentifier })
        XCTAssertTrue(captured.matches(command: "ceylon-test-download"))
        XCTAssertTrue(captured.matches(command: binary.path))
        child.terminate()
        child.waitUntilExit()
        XCTAssertFalse(try ProcessSnapshot.capture().contains { $0.id == child.processIdentifier })
    }

    func testAbsoluteScriptRuleUsesInterpreterWorkingDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("job.sh")
        try Data("read line\n".utf8).write(to: file)
        let child = Process()
        child.currentDirectoryURL = directory
        child.standardInput = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["./job.sh"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let captured = try capture(child)
        XCTAssertTrue(captured.matches(command: file.path))
        XCTAssertTrue(captured.matches(command: "job.sh"))
        XCTAssertFalse(captured.matches(command: "/unrelated/job.sh"))
    }

    func testLiveCLIExecutableAndKernelArgumentsAreDetected() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, agent) in [("codex", CodingAgent.codexCLI), ("claude", CodingAgent.claudeCLI)] {
            let binary = directory.appendingPathComponent(name)
            try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
            let child = Process()
            child.executableURL = binary
            child.arguments = ["30"]
            try child.run()
            defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
            let captured = try capture(child)
            XCTAssertEqual(captured.codingAgent, agent)
            XCTAssertEqual(captured.arguments.last, "30")
            child.terminate()
            child.waitUntilExit()
        }
    }

    func testFrameworkPythonScriptsMatch() {
        let python = "/opt/homebrew/Frameworks/Python.framework/Versions/3.15/Resources/Python.app/Contents/MacOS/Python"
        XCTAssertTrue(RunningProcessInfo.needsArguments(executableName: "Python"))
        let job = process(python, arguments: ["python3", "-u", "/tmp/myjob.py", "wget"])
        XCTAssertTrue(job.matches(command: "myjob.py"))
        XCTAssertTrue(job.matches(command: "/tmp/myjob.py"))
        XCTAssertTrue(job.matches(command: "python3"))
        XCTAssertFalse(job.matches(command: "wget"))
        XCTAssertFalse(process(python, arguments: ["python3", "-c", "wget"]).matches(command: "wget"))
        XCTAssertTrue(process(python, arguments: ["python3", "-u", "-m", "build_job", "wget"]).matches(command: "build_job"))
        XCTAssertFalse(process(python, arguments: ["python3", "-m", "build_job", "wget"]).matches(command: "wget"))
    }

    func testShellOptionsBeforeAScriptDoNotHideIt() {
        for options in [[], ["-e"], ["-eu"], ["-eo", "pipefail"], ["-euo", "pipefail"], ["+x"], ["-O", "extglob"],
                        ["--norc", "-e"], ["--rcfile", "/tmp/rc"], ["-e", "--"]] {
            let script = process("/bin/bash", arguments: ["bash"] + options + ["/tmp/backup", "wget"])
            XCTAssertTrue(script.matches(command: "backup"), "\(options)")
            XCTAssertFalse(script.matches(command: "wget"), "\(options)")
            XCTAssertFalse(script.matches(command: "pipefail"), "\(options)")
        }
        for options in [["-c"], ["-ec"], ["-lc"], ["-s"], ["-eo", "pipefail", "-c"]] {
            XCTAssertFalse(process("/bin/bash", arguments: ["bash"] + options + ["wget"]).matches(command: "wget"), "\(options)")
        }
        XCTAssertFalse(process("/opt/homebrew/bin/fish", arguments: ["fish", "--command", "wget"]).matches(command: "wget"))
        XCTAssertTrue(process("/usr/bin/perl", arguments: ["perl", "-w", "/tmp/report"]).matches(command: "report"))
        XCTAssertFalse(process("/usr/bin/perl", arguments: ["perl", "-e", "report"]).matches(command: "report"))
    }

    func testLiveScriptWithShebangOptionIsDetected() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("ceylon-test-backup")
        try Data("#!/bin/bash -e\nread line\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let child = Process()
        child.executableURL = file
        child.standardInput = Pipe()
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let captured = try capture(child)
        XCTAssertTrue(captured.matches(command: "ceylon-test-backup"))
        XCTAssertTrue(captured.matches(command: file.path))
    }

    private func launched(_ executable: String, as path: String, arguments: [String] = []) -> RunningProcessInfo {
        var info = process(executable, arguments: arguments)
        info.launchPath = path
        return info
    }

    func testLinksAndLaunchersMatchTheNameTheyWereRunAs() {
        let tar = launched("/usr/bin/bsdtar", as: "/usr/bin/tar")
        XCTAssertTrue(tar.matches(command: "tar"))
        XCTAssertTrue(tar.matches(command: "bsdtar"))
        XCTAssertFalse(launched("/usr/bin/bsdtar", as: "/usr/bin/bsdtar").matches(command: "tar"))
        for folder in ["/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"] {
            let make = launched("\(folder)/usr/bin/gnumake", as: "\(folder)/usr/bin/make")
            for rule in ["make", "gnumake", "/usr/bin/make"] { XCTAssertTrue(make.matches(command: rule), rule) }
            for rule in ["cmake", "/usr/bin/git", "/opt/homebrew/bin/make"] { XCTAssertFalse(make.matches(command: rule), rule) }
        }
        let homebrew = launched("/opt/homebrew/Cellar/make/4.4.1/bin/gmake", as: "/opt/homebrew/opt/make/libexec/gnubin/make")
        XCTAssertTrue(homebrew.matches(command: "make"))
        XCTAssertFalse(homebrew.matches(command: "/usr/bin/make"))
    }

    func testFirstArgumentCountsOnlyWhenItNamesACommandInTheSameFolder() {
        func launchPath(_ path: String, _ arguments: [String]) -> String? {
            var count = Int32(arguments.count)
            var data = Data(bytes: &count, count: MemoryLayout<Int32>.size)
            let padding = String(repeating: "\0", count: 8 - path.utf8.count % 8)
            data.append(Data((path + padding + arguments.joined(separator: "\0") + "\0/bin/ls=do-not-read\0").utf8))
            return ProcessSnapshot.launchPath(data)
        }
        XCTAssertEqual(launchPath("/usr/bin/tar", ["tar", "-tf", "-"]), "/usr/bin/tar")
        XCTAssertEqual(launchPath("/bin/bash", ["/bin/sh", "job.sh"]), "/bin/sh")
        for title in ["make", "/usr/bin/make", "/bin/ceylon-no-such-command", "npm run build", "-sleep", ""] {
            XCTAssertEqual(launchPath("/bin/sleep", [title, "/bin/ls"]), "/bin/sleep", title)
        }
        XCTAssertEqual(launchPath("/bin/sleep", []), "/bin/sleep")
        XCTAssertNil(ProcessSnapshot.launchPath(Data()))
    }

    func testNpmMatchesItsTitleButNotTheWordsAfterIt() {
        let node = "/opt/homebrew/Cellar/node/26.15.1/bin/node"
        for title in ["npm", "npm run build", "npm install /tmp/wget", "npm run exec"] {
            let npm = process(node, arguments: [title, "", ""])
            XCTAssertTrue(npm.matches(command: "npm"), title)
            for rule in ["npx", "run", "build", "exec", "wget", "/tmp/wget"] { XCTAssertFalse(npm.matches(command: rule), "\(title): \(rule)") }
        }
        let npx = process(node, arguments: ["npm exec wget", "", ""])
        XCTAssertTrue(npx.matches(command: "npx"))
        // Agents leave tool servers running through npx, which would hold an npm rule all day.
        XCTAssertFalse(npx.matches(command: "npm"))
        XCTAssertFalse(npx.matches(command: "wget"))
        for other in [process("/bin/sleep", arguments: ["npm run build", "9"]), process(node, arguments: ["npm-watch build", ""]),
                      process(node, arguments: ["node", "/tmp/server.js", "npm"]), process(node, arguments: ["server npm", ""])] {
            XCTAssertFalse(other.matches(command: "npm"), other.arguments[0])
        }
    }

    func testNpmPathMatchesOnlyTheCopyBesideItsNode() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["used", "other"] {
            let folder = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
            for command in ["npm", "npx"] {
                try Data().write(to: folder.appendingPathComponent("\(command)-cli.js"))
                try FileManager.default.createSymbolicLink(atPath: folder.path + "/bin/\(command)", withDestinationPath: "../\(command)-cli.js")
            }
        }
        for (title, command, sibling) in [("npm run build", "npm", "npx"), ("npm exec build", "npx", "npm")] {
            let running = launched("/opt/homebrew/Cellar/node/26.15.1/bin/node", as: directory.path + "/used/bin/node", arguments: [title, ""])
            XCTAssertTrue(running.matches(command: directory.path + "/used/bin/\(command)"), title)
            XCTAssertTrue(running.matches(command: directory.path + "/used/\(command)-cli.js"), title)
            XCTAssertFalse(running.matches(command: directory.path + "/used/bin/\(sibling)"), title)
            XCTAssertFalse(running.matches(command: directory.path + "/other/bin/\(command)"), title)
        }
    }

    /// Starts a command that waits for input, then hands over its process once it has settled into its final name.
    private func withLiveCommand(_ path: String, _ arguments: [String], in directory: URL, until isReady: (RunningProcessInfo) -> Bool,
                                 check: (RunningProcessInfo) -> Void) throws {
        let child = Process(), input = Pipe()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = arguments
        child.currentDirectoryURL = directory
        child.environment = ["PATH": (path as NSString).deletingLastPathComponent + ":/usr/bin:/bin", "HOME": directory.path,
                             "npm_config_update_notifier": "false"]
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        // Closing the input also ends anything the command started.
        defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let deadline = Date().addingTimeInterval(10)
        var found: RunningProcessInfo?
        repeat {
            found = try ProcessSnapshot.capture().first { $0.id == child.processIdentifier }
            if let found, isReady(found) { return check(found) }
            usleep(20_000)
        } while Date() < deadline
        XCTFail("\(path) didn’t settle: \(found?.executablePath ?? "not running")")
    }

    func testLiveTarAndMakeMatchTheirOwnNames() throws {
        let directory = FileManager.default.temporaryDirectory
        for (path, arguments, executable) in [("/usr/bin/tar", ["-tf", "-"], "bsdtar"), ("/usr/bin/make", ["-f", "-"], "gnumake")] {
            try withLiveCommand(path, arguments, in: directory, until: { $0.executableName == executable }) { running in
                for rule in [(path as NSString).lastPathComponent, path, executable] { XCTAssertTrue(running.matches(command: rule), rule) }
                for rule in ["npm", "wget", "/usr/bin/git"] { XCTAssertFalse(running.matches(command: rule), rule) }
            }
        }
        let rules = ["tar", "make", "npm", "/usr/bin/tar", "/usr/bin/make"]
        try withLiveCommand("/bin/sh", ["-c", "read line"] + rules, in: directory, until: { $0.arguments.last == rules.last }) { running in
            for rule in rules { XCTAssertFalse(running.matches(command: rule), rule) }
        }
    }

    func testLiveNpmMatchesAfterReplacingItsArguments() throws {
        let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let folder = folders.first(where: { folder in
            ["npm", "npx", "node"].allSatisfy { FileManager.default.isExecutableFile(atPath: "\(folder)/\($0)") }
        }) else { throw XCTSkip("npm isn’t installed.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"scripts":{"wget":"read line"}}"#.utf8).write(to: directory.appendingPathComponent("package.json"))
        try withLiveCommand("\(folder)/npm", ["run", "wget"], in: directory, until: { $0.arguments.first == "npm run wget" }) { running in
            for rule in ["npm", "\(folder)/npm"] { XCTAssertTrue(running.matches(command: rule), rule) }
            for rule in ["npx", "run", "wget", "/usr/bin/npm"] { XCTAssertFalse(running.matches(command: rule), rule) }
        }
        try withLiveCommand("\(folder)/npx", ["-c", "read line"], in: directory, until: { $0.arguments.first == "npm exec" }) { running in
            for rule in ["npx", "\(folder)/npx"] { XCTAssertTrue(running.matches(command: rule), rule) }
            for rule in ["npm", "\(folder)/npm", "exec"] { XCTAssertFalse(running.matches(command: rule), rule) }
        }
    }

    func testDenoBunAndNodeWatchScriptsMatch() {
        for (name, options) in [("deno", ["run", "-A"]), ("deno", ["run", "-r", "--allow-net=example.test"]), ("deno", ["--quiet", "run", "--config", "wget"]), ("deno", []),
                                ("bun", ["run"]), ("bun", ["--watch", "run"]), ("bun", ["--cwd", "wget"]), ("bun", []), ("node", ["--watch"]), ("node", ["--watch-path", "wget"])] {
            let job = process("/opt/homebrew/bin/\(name)", arguments: [name] + options + ["job.ts", "wget"])
            XCTAssertTrue(job.matches(command: "job.ts"), "\(name) \(options)")
            XCTAssertFalse(job.matches(command: "wget") || job.matches(command: "run"), "\(name) \(options)")
        }
        XCTAssertFalse(process("/opt/homebrew/bin/bun", arguments: ["bun", "install", "wget"]).matches(command: "install"))
        XCTAssertFalse(process("/opt/homebrew/bin/deno", arguments: ["deno", "run", "--unknown", "wget"]).matches(command: "wget"))
        XCTAssertFalse(process("/opt/homebrew/bin/bun", arguments: ["bun", "-e", "wget"]).matches(command: "wget"))
        XCTAssertFalse(process("/usr/bin/ruby", arguments: ["ruby", "-m", "wget"]).matches(command: "wget"))
    }

    func testPiIsRecognizedAfterRenamingItsProcess() {
        let node = "/opt/homebrew/Cellar/node/26.15.1/bin/node"
        XCTAssertEqual(process(node, arguments: ["pi", "", ""]).codingAgent, .piCLI)
        XCTAssertEqual(process(node, arguments: ["node", "/opt/homebrew/bin/pi"]).codingAgent, .piCLI)
        XCTAssertNil(process(node, arguments: ["node", "/tmp/raspberry.js", "pi"]).codingAgent)
    }

    /// top is setuid root, so it stands in for a command started with sudo.
    func testCommandsRunningAsRootMatchButSystemServicesDoNot() throws {
        let top = Process()
        top.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        top.arguments = ["-l", "0", "-s", "5"]
        top.standardOutput = FileHandle.nullDevice
        try top.run()
        defer { top.terminate(); top.waitUntilExit() }
        usleep(200_000)
        let running = try ProcessSnapshot.capture()
        XCTAssertTrue(try XCTUnwrap(running.first { $0.id == top.processIdentifier }).matches(command: "top"))
        XCTAssertFalse(running.contains { $0.executableName == "WindowServer" || $0.executableName == "launchd" })
    }
}
