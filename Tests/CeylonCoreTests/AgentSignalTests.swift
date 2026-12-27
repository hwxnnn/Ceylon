import XCTest
@testable import CeylonCore

final class AgentSignalTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func process(_ path: String, pid: Int32 = 10, parent: Int32 = 1, arguments: [String] = []) -> RunningProcessInfo {
        RunningProcessInfo(id: pid, parentID: parent, executablePath: path, arguments: arguments)
    }

    func testNewCLIEntryPointsAndInterpreterPackagesAreRecognized() {
        XCTAssertEqual(process("/bin/cursor-agent").codingAgent, .cursorCLI)
        XCTAssertEqual(process("/Users/me/.local/share/cursor-agent/versions/1/agent").codingAgent, .cursorCLI)
        XCTAssertEqual(process("/bin/opencode").codingAgent, .opencodeCLI)
        XCTAssertEqual(process("/bin/pi").codingAgent, .piCLI)
        XCTAssertEqual(process("/bin/node", arguments: ["node", "/opt/lib/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"]).codingAgent, .piCLI)
        XCTAssertEqual(process("/bin/node", arguments: ["node", "/opt/lib/node_modules/@mariozechner/pi-coding-agent/dist/cli.js"]).codingAgent, .piCLI)
        XCTAssertEqual(process("/bin/node", arguments: ["node", "/opt/lib/node_modules/opencode-ai/bin/opencode"]).codingAgent, .opencodeCLI)
        XCTAssertNil(process("/usr/bin/agent").codingAgent)
        XCTAssertNil(process("/usr/bin/node", arguments: ["node", "/unrelated/cli.js", "pi", "opencode"]).codingAgent)
        XCTAssertNil(process("/bin/echo", arguments: ["echo", "cursor-agent"]).codingAgent)
    }

    func testFreshLifecycleSignalsRequireTheCorrectLiveOwnerAndProcessStart() throws {
        let store = AgentSignalStore(directory: try directory())
        for (family, path, expected) in [("cursor", "/bin/cursor-agent", CodingAgent.cursorCLI),
                                         ("opencode", "/bin/opencode", .opencodeCLI), ("pi", "/bin/pi", .piCLI)] {
            let signal = AgentSignal(family: family, session: family, pid: 10, startedAt: 900,
                                     updatedAt: 999, working: true)
            try store.write(signal)
            XCTAssertTrue(store.activeAgents(processes: [process(path)], applications: [], now: now,
                                              startTime: { _ in 900 }).contains(expected))
            XCTAssertTrue(store.activeAgents(processes: [], applications: [], now: now,
                                              startTime: { _ in 900 }).isEmpty)
            XCTAssertTrue(store.activeAgents(processes: [process(path)], applications: [], now: now,
                                              startTime: { _ in 950 }).isEmpty)
            XCTAssertTrue(store.activeAgents(processes: [process("/bin/sleep")], applications: [], now: now,
                                              startTime: { _ in 900 }).isEmpty)
            try store.write(AgentSignal(family: family, session: family, pid: 10, startedAt: 900,
                                         updatedAt: 999, working: false))
            XCTAssertTrue(store.activeAgents(processes: [process(path)], applications: [], now: now,
                                              startTime: { _ in 900 }).isEmpty)
        }
    }

    func testLeasesExpireAndFutureOrUnknownRecordsDoNotHoldAwake() throws {
        let store = AgentSignalStore(directory: try directory())
        let processes = [process("/bin/pi")]
        for (time, version) in [(964.0, 1), (1_010.0, 1), (999.0, 2)] {
            var signal = AgentSignal(family: "pi", session: "test", pid: 10, startedAt: 900,
                                     updatedAt: time, working: true)
            signal.version = version
            try store.write(signal)
            XCTAssertTrue(store.activeAgents(processes: processes, applications: [], now: now,
                                              startTime: { _ in 900 }).isEmpty)
        }
    }

    func testScannerLeavesExpiredFilesToPublisher() throws {
        let root = try directory()
        let store = AgentSignalStore(directory: root)
        var signal = AgentSignal(family: "pi", session: "retry", pid: 10, startedAt: 900,
                                 updatedAt: 950, working: true)
        try store.write(signal)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        XCTAssertTrue(store.activeAgents(processes: [process("/bin/pi")], applications: [], now: now,
                                         startTime: { _ in 900 }).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        signal.updatedAt = 999
        try store.write(signal)
        XCTAssertEqual(store.activeAgents(processes: [process("/bin/pi")], applications: [], now: now,
                                          startTime: { _ in 900 }), [.piCLI])
        signal.working = false
        try store.write(signal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try store.write(signal)
    }

    func testCursorLeaseAndIndependentGenerations() throws {
        let store = AgentSignalStore(directory: try directory())
        let processes = [process("/bin/cursor-agent")]
        for session in ["chat/one", "chat/two"] {
            try store.write(AgentSignal(family: "cursor", session: session, pid: 10, startedAt: 900,
                                         updatedAt: 800, working: true))
        }
        XCTAssertEqual(store.activeAgents(processes: processes, applications: [], now: now,
                                           startTime: { _ in 900 }), [.cursorCLI])
        try store.write(AgentSignal(family: "cursor", session: "chat/one", pid: 10, startedAt: 900,
                                     updatedAt: 999, working: false))
        XCTAssertEqual(store.activeAgents(processes: processes, applications: [], now: now,
                                           startTime: { _ in 900 }), [.cursorCLI])
        store.endCursorSession("chat", pid: 10)
        XCTAssertTrue(store.activeAgents(processes: processes, applications: [], now: now,
                                          startTime: { _ in 900 }).isEmpty)
        try store.write(AgentSignal(family: "cursor", session: "expired", pid: 10, startedAt: 600,
                                     updatedAt: 699, working: true))
        XCTAssertTrue(store.activeAgents(processes: processes, applications: [], now: now,
                                          startTime: { _ in 600 }).isEmpty)
    }

    func testOpenCodeBackendIsAttributedToItsDesktopParent() throws {
        let store = AgentSignalStore(directory: try directory())
        try store.write(AgentSignal(family: "opencode", session: "test", pid: 10, startedAt: 900,
                                     updatedAt: 999, working: true))
        let processes = [process("/bin/opencode", parent: 20), process("/Applications/OpenCode.app/Contents/MacOS/OpenCode", pid: 20)]
        let apps = [RunningApplicationInfo(processID: 20, bundleIdentifier: "ai.opencode.desktop", path: "/Applications/OpenCode.app")]
        XCTAssertEqual(store.activeAgents(processes: processes, applications: apps, now: now,
                                           startTime: { _ in 900 }), [.opencodeDesktop])
    }

    func testLivePiOwnerExitReleasesFreshSignal() throws {
        let root = try directory()
        let binary = root.appendingPathComponent("pi")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let store = AgentSignalStore(directory: root.appendingPathComponent("signals"))
        try store.write(AgentSignal(family: "pi", session: "live", pid: child.processIdentifier,
                                     startedAt: try XCTUnwrap(ProcessSnapshot.startTime(for: child.processIdentifier)),
                                     updatedAt: Date().timeIntervalSince1970, working: true))
        XCTAssertEqual(store.activeAgents(processes: try ProcessSnapshot.capture(), applications: []), [.piCLI])
        child.terminate()
        child.waitUntilExit()
        XCTAssertTrue(store.activeAgents(processes: try ProcessSnapshot.capture(), applications: []).isEmpty)
    }

    func testCursorHooksMergePreservesExistingEntriesAndIsIdempotent() throws {
        let original = Data(#"{"version":1,"custom":"keep","hooks":{"stop":[{"command":"existing-command"}],"beforeReadFile":[{"command":"security-check"}]}}"#.utf8)
        let command = "'/Applications/Ceylon.app/Contents/MacOS/Ceylon' --ceylon-cursor-hook"
        let merged = try CursorHookConfiguration.merging(original, command: command)
        XCTAssertEqual(merged, try CursorHookConfiguration.merging(merged, command: command))
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        let hooks = try XCTUnwrap(config["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(config["custom"] as? String, "keep")
        XCTAssertEqual(hooks["beforeReadFile"]?.first?["command"] as? String, "security-check")
        XCTAssertEqual(hooks["stop"]?.count, 2)
        XCTAssertEqual(hooks["stop"]?.first?["command"] as? String, "existing-command")
        XCTAssertThrowsError(try CursorHookConfiguration.merging(Data(#"{"hooks":[]}"#.utf8), command: command))
    }

    func testAntigravityDesktopAndCLIProcessesAreRecognized() {
        XCTAssertEqual(process("/Applications/Antigravity.app/Contents/MacOS/Antigravity").codingAgent, .antigravityDesktop)
        XCTAssertEqual(process("/Applications/Antigravity.app/Contents/Resources/bin/language_server").codingAgent, .antigravityDesktop)
        XCTAssertEqual(process("/opt/homebrew/Caskroom/antigravity-cli/1.5.22/antigravity").codingAgent, .antigravityCLI)
        XCTAssertEqual(process("/usr/local/bin/agy").codingAgent, .antigravityCLI)
        XCTAssertNil(process("/Applications/Other.app/Contents/Resources/bin/language_server").codingAgent)
        XCTAssertNil(process("/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper").codingAgent)
    }

    func testAntigravitySignalsMapToDesktopOrCLIOwner() throws {
        let store = AgentSignalStore(directory: try directory())
        try store.write(AgentSignal(family: "antigravity", session: "c1", pid: 10, startedAt: 900, updatedAt: 800, working: true))
        let server = process("/Applications/Antigravity.app/Contents/Resources/bin/language_server", pid: 10, parent: 5)
        let app = process("/Applications/Antigravity.app/Contents/MacOS/Antigravity", pid: 5)
        // Hook leases survive long tool runs for five minutes.
        XCTAssertEqual(store.activeAgents(processes: [server, app], applications: [], now: now, startTime: { _ in 900 }), [.antigravityDesktop])
        XCTAssertEqual(store.activeAgents(processes: [process("/opt/bin/antigravity")], applications: [], now: now,
                                          startTime: { _ in 900 }), [.antigravityCLI])
        XCTAssertTrue(store.activeAgents(processes: [process("/opt/bin/antigravity")], applications: [],
                                         now: Date(timeIntervalSince1970: 1_200), startTime: { _ in 900 }).isEmpty)
    }

    func testAntigravityLifecycleEvents() {
        for event in ["PreInvocation", "PostInvocation", "PostToolUse"] {
            XCTAssertEqual(AntigravityActivityEvent.working(event, payload: [:]), true)
        }
        XCTAssertEqual(AntigravityActivityEvent.working("Stop", payload: ["terminationReason": "USER_CANCELED"]), false)
        // A command still running in the background brings Antigravity back when it finishes.
        XCTAssertEqual(AntigravityActivityEvent.working("Stop", payload: ["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]), true)
        XCTAssertEqual(AntigravityActivityEvent.working("Stop", payload: ["terminationReason": "NO_TOOL_CALL", "fullyIdle": true]), false)
        XCTAssertEqual(AntigravityActivityEvent.working("Stop", payload: ["terminationReason": "USER_CANCELED", "fullyIdle": false]), false)
        XCTAssertNil(AntigravityActivityEvent.working("SessionStart", payload: [:]))
        XCTAssertNil(AntigravityActivityEvent.working("PreToolUse", payload: [:]))
    }

    func testAntigravityHooksMergePreserveOtherHooksAndRemoveCleanly() throws {
        let command = "'/Applications/Ceylon.app/Contents/MacOS/Ceylon' --ceylon-antigravity-hook"
        let original = Data(#"{"lint":{"PostToolUse":[{"matcher":"run_command","hooks":[{"command":"./lint.sh"}]}]}}"#.utf8)
        let merged = try AntigravityHookConfiguration.merging(original, command: command)
        XCTAssertEqual(merged, try AntigravityHookConfiguration.merging(merged, command: command))
        XCTAssertTrue(AntigravityHookConfiguration.containsCeylonHook(merged))
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        XCTAssertNotNil(config["lint"])
        let hook = try XCTUnwrap(config["ceylon-activity"] as? [String: Any])
        XCTAssertNil(hook["PreToolUse"])
        XCTAssertEqual((hook["PostToolUse"] as? [[String: Any]])?.first?["matcher"] as? String, "*")
        XCTAssertEqual((hook["Stop"] as? [[String: Any]])?.first?["command"] as? String, command)
        let removed = try XCTUnwrap(AntigravityHookConfiguration.removing(merged))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: removed) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: original) as? NSDictionary)
        XCTAssertNil(try AntigravityHookConfiguration.removing(AntigravityHookConfiguration.merging(nil, command: command)))
        XCTAssertThrowsError(try AntigravityHookConfiguration.merging(Data("[]".utf8), command: command))
    }

    func testAntigravityInstallerCreatesAndRemovesSharedHooksFile() throws {
        let root = try directory()
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
        let installer = AgentIntegrationInstaller(home: root, resources: resources,
            executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        XCTAssertEqual(installer.availableTools, [.antigravity])
        try installer.install()
        XCTAssertEqual(installer.installedTools, [.antigravity])
        let hooks = root.appendingPathComponent(".gemini/config/hooks.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooks.appendingPathExtension("ceylon-backup").path))
        try installer.uninstall()
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooks.path))
    }

    func testCursorIdleAndCompletionEventsDoNotStartWork() {
        XCTAssertNil(CursorActivityEvent.working("sessionStart", payload: [:]))
        XCTAssertEqual(CursorActivityEvent.working("beforeSubmitPrompt", payload: [:]), true)
        for event in ["stop", "afterAgentResponse", "sessionEnd"] {
            XCTAssertEqual(CursorActivityEvent.working(event, payload: [:]), false)
        }
        XCTAssertEqual(CursorActivityEvent.working("postToolUseFailure", payload: ["failure_type": "permission_denied"]), false)
        XCTAssertEqual(CursorActivityEvent.working("postToolUseFailure", payload: ["is_interrupt": true]), false)
    }

    func testInstallerUsesCustomRootsAndBacksUpCursorConfig() throws {
        let root = try directory()
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        let cursor = root.appendingPathComponent(".cursor/hooks.json")
        try FileManager.default.createDirectory(at: cursor.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"version":1,"hooks":{"stop":[{"command":"keep-me"}]}}"#.utf8)
        try original.write(to: cursor)
        for folder in ["opencode", "pi", ".gemini/config"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let installer = AgentIntegrationInstaller(home: root, resources: resources,
            executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"),
            environment: ["OPENCODE_CONFIG_DIR": root.appendingPathComponent("opencode").path,
                          "PI_CODING_AGENT_DIR": root.appendingPathComponent("pi").path])
        try installer.install()
        try installer.install()
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("opencode/plugins/ceylon-activity.js").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("pi/extensions/ceylon-activity.js").path))
        XCTAssertEqual(try Data(contentsOf: cursor.appendingPathExtension("ceylon-backup")), original)
        XCTAssertEqual(Set(installer.installedTools), [.cursor, .opencode, .pi, .antigravity])
    }

    func testInstallerLeavesAgentsThatAreNotInstalledUntouched() throws {
        let root = try directory()
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".pi/agent"), withIntermediateDirectories: true)
        let installer = AgentIntegrationInstaller(home: root, resources: resources,
            executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        XCTAssertEqual(installer.availableTools, [.pi])
        try installer.install()
        XCTAssertEqual(installer.installedTools, [.pi])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".cursor").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".config").path))
    }

    func testUninstallRemovesOnlyCeylonFilesAndHooks() throws {
        let root = try directory()
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        let cursor = root.appendingPathComponent(".cursor/hooks.json")
        try FileManager.default.createDirectory(at: cursor.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"hooks":{"stop":[{"command":"keep-me"}]}}"#.utf8).write(to: cursor)
        let pluginFolder = root.appendingPathComponent(".config/opencode/plugins")
        try FileManager.default.createDirectory(at: pluginFolder, withIntermediateDirectories: true)
        let otherPlugin = pluginFolder.appendingPathComponent("other.js")
        try Data("// Someone else's plugin\n".utf8).write(to: otherPlugin)
        let installer = AgentIntegrationInstaller(home: root, resources: resources,
            executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        try installer.install()
        XCTAssertEqual(Set(installer.installedTools), [.cursor, .opencode])

        try installer.uninstall()
        XCTAssertTrue(installer.installedTools.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherPlugin.path))
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cursor)) as? [String: Any])
        let hooks = try XCTUnwrap(config["hooks"] as? [String: Any])
        XCTAssertEqual(Array(hooks.keys), ["stop"])
        XCTAssertEqual((hooks["stop"] as? [[String: Any]])?.compactMap { $0["command"] as? String }, ["keep-me"])
    }

    func testInstallerPreservesAnUnownedAdapterFile() throws {
        let root = try directory()
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        let file = root.appendingPathComponent(".config/opencode/plugins/ceylon-activity.js")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let custom = Data("// A user-owned integration\n".utf8)
        try custom.write(to: file)
        let installer = AgentIntegrationInstaller(home: root, resources: resources,
            executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
        XCTAssertThrowsError(try installer.install())
        XCTAssertEqual(try Data(contentsOf: file), custom)
    }

    func testCursorCLILauncherWithSystemCAFlagIsRecognized() {
        let script = "/Users/me/.local/share/cursor-agent/versions/1/index.js"
        let node = "/Users/me/.local/share/cursor-agent/versions/1/node"
        XCTAssertEqual(process(node, arguments: ["cursor-agent", "--use-system-ca", script]).codingAgent, .cursorCLI)
        XCTAssertEqual(process(node, arguments: ["cursor-agent", script]).codingAgent, .cursorCLI)
        XCTAssertNil(process(node, arguments: ["node", "--use-system-ca", "/tmp/index.js"]).codingAgent)
    }

    private func installer(home: URL) -> AgentIntegrationInstaller {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        return AgentIntegrationInstaller(home: home, resources: resources,
            executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"))
    }

    func testInvalidHooksFileDoesNotBlockOtherAgents() throws {
        let root = try directory()
        for folder in [".cursor", ".pi/agent", ".config/opencode", ".gemini/config"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let cursor = root.appendingPathComponent(".cursor/hooks.json")
        let invalid = Data("{ // comment\n}".utf8)
        try invalid.write(to: cursor)
        let installer = installer(home: root)
        XCTAssertThrowsError(try installer.install()) { XCTAssertTrue($0.localizedDescription.contains("Cursor")) }
        XCTAssertEqual(try Data(contentsOf: cursor), invalid)
        XCTAssertEqual(Set(installer.installedTools), [.opencode, .pi, .antigravity])
        try Data().write(to: cursor)
        try installer.install()
        XCTAssertEqual(Set(installer.installedTools), [.cursor, .opencode, .pi, .antigravity])
    }

    func testHooksAreWrittenThroughSymbolicLinks() throws {
        let root = try directory()
        let manager = FileManager.default
        let dotfiles = root.appendingPathComponent("dotfiles")
        try manager.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        for (folder, name) in [(".cursor", "cursor.json"), (".gemini/config", "antigravity.json")] {
            let target = dotfiles.appendingPathComponent(name)
            try Data("{}".utf8).write(to: target)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
            try manager.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
            try manager.createSymbolicLink(at: root.appendingPathComponent(folder + "/hooks.json"), withDestinationURL: target)
        }
        let installer = installer(home: root)
        for installing in [true, false] {
            if installing { try installer.install() } else { try installer.uninstall() }
            XCTAssertEqual(installer.installedTools.count, installing ? 2 : 0)
            for (folder, name) in [(".cursor", "cursor.json"), (".gemini/config", "antigravity.json")] {
                let target = dotfiles.appendingPathComponent(name)
                XCTAssertNoThrow(try manager.destinationOfSymbolicLink(atPath: root.appendingPathComponent(folder + "/hooks.json").path))
                XCTAssertEqual(try String(contentsOf: target, encoding: .utf8).contains("Ceylon.app"), installing)
                XCTAssertEqual(try manager.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int, 0o644)
            }
        }
    }

    func testMalformedHooksAreReportedAndCanBeRemovedOnceRepaired() throws {
        let root = try directory()
        for folder in [".cursor", ".gemini/config", ".pi/agent"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        XCTAssertFalse(installer(home: root).hasPluginRemnants)
        try installer(home: root).install()
        XCTAssertTrue(installer(home: root).hasPluginRemnants)
        let files = [AgentIntegrationInstaller.Tool.cursor, .antigravity].map(installer(home: root).file)
        func contents() throws -> [Data] { try files.map { try Data(contentsOf: $0) } }
        let valid = try contents()
        for (file, data) in zip(files, valid) { try (data + Data("<<<<<<< HEAD\n".utf8)).write(to: file) }
        let malformed = try contents()
        // The second time is after reopening Ceylon.
        for _ in 1...2 {
            XCTAssertThrowsError(try installer(home: root).uninstall()) {
                XCTAssertTrue($0.localizedDescription.contains("Cursor") && $0.localizedDescription.contains("Antigravity"))
            }
            XCTAssertEqual(try contents(), malformed)
            XCTAssertEqual(installer(home: root).installedTools, [])
            XCTAssertFalse(FileManager.default.fileExists(atPath: installer(home: root).file(for: .pi).path))
            XCTAssertTrue(installer(home: root).hasPluginRemnants)
        }
        for (file, data) in zip(files, valid) { try data.write(to: file) }
        try installer(home: root).uninstall()
        XCTAssertFalse(installer(home: root).hasPluginRemnants)
        XCTAssertFalse(try String(contentsOf: files[0], encoding: .utf8).contains("Ceylon"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[1].path))
        try installer(home: root).uninstall()
    }

    func testCeylonHooksInUnexpectedPlacesAreNotSkipped() throws {
        let installer = installer(home: try directory())
        for tool in [AgentIntegrationInstaller.Tool.cursor, .antigravity] {
            try FileManager.default.createDirectory(at: installer.root(for: tool), withIntermediateDirectories: true)
        }
        let cursor = installer.file(for: .cursor), antigravity = installer.file(for: .antigravity)
        let hook = #"{"command":"'/Applications/Ceylon.app/Contents/MacOS/Ceylon' --ceylon-cursor-hook"}"#
        for text in [#"{"hooks":{"stop":[\#(hook),"note"]}}"#, #"{"hooks":{"stop":\#(hook)}}"#, #"{"hooks":[\#(hook)]}"#, "[\(hook)]",
                     #"{"hooks":{"stop":[\#(hook)],"sessionEnd":[{"hooks":[\#(hook)]}]}}"#] {
            try Data(text.utf8).write(to: cursor)
            XCTAssertTrue(installer.hasPluginRemnants, text)
            XCTAssertThrowsError(try installer.uninstall(), text) { XCTAssertTrue($0.localizedDescription.contains("Cursor")) }
            XCTAssertEqual(try String(contentsOf: cursor, encoding: .utf8), text)
        }
        try FileManager.default.removeItem(at: cursor)
        // The whole named hook is Ceylon's, so it can go even if part of it is missing.
        let part = #"{"PreInvocation":[{"command":"'/Applications/Ceylon.app/Contents/MacOS/Ceylon' --ceylon-antigravity-hook"}]}"#
        try Data(#"{"mine":{"Stop":[]},"ceylon-activity":\#(part)}"#.utf8).write(to: antigravity)
        XCTAssertEqual(installer.installedTools, [])
        XCTAssertTrue(installer.hasPluginRemnants)
        try installer.uninstall()
        XCTAssertEqual(try String(contentsOf: antigravity, encoding: .utf8), #"{"mine":{"Stop":[]}}"#)
        XCTAssertFalse(installer.hasPluginRemnants)
    }

    func testFilesWithoutAnythingOfCeylonsAreNotRemnants() throws {
        let installer = installer(home: try directory())
        for (tool, text) in [(AgentIntegrationInstaller.Tool.cursor, ""), (.cursor, "{ // comment\n}"), (.cursor, "[]"),
                             (.cursor, #"{"hooks":{"stop":[{"command":"mine"}]},"notes":"Ceylon --ceylon-cursor-hook"}"#),
                             (.antigravity, "{"), (.antigravity, #"{"ceylon-activity":{"Stop":[{"command":"mine"}]}}"#),
                             (.opencode, "// Mine"), (.pi, "")] {
            let file = installer.file(for: tool)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            XCTAssertFalse(installer.hasPluginRemnants, text)
            try installer.uninstall()
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        }
    }

    func testAHooksFileThatCannotBeReadIsReported() throws {
        let manager = FileManager.default
        let installer = installer(home: try directory())
        try manager.createDirectory(at: installer.root(for: .cursor), withIntermediateDirectories: true)
        try installer.install()
        let cursor = installer.file(for: .cursor)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cursor.path)
        try XCTSkipIf(manager.isReadableFile(atPath: cursor.path), "This account can read any file.")
        XCTAssertTrue(installer.hasPluginRemnants)
        XCTAssertThrowsError(try installer.uninstall())
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cursor.path)
        try installer.uninstall()
        XCTAssertFalse(installer.hasPluginRemnants)
    }

    func testHookEditsKeepTheFormattingOfTheFile() throws {
        let command = "'/Applications/Ceylon.app/Contents/MacOS/Ceylon'" + CursorHookConfiguration.suffix
        for original in ["{\n    \"version\": 1,\n    \"hooks\": {\n        \"stop\": [\n            { \"command\": \"/bin/a, \\\"]}\\\"\", \"timeout\": 1.50 }\n        ],\n        \"zeta\": []\n    }\n}\n",
                         #"{"version":1,"hooks":{"stop":[{"command":"existing"}],"beforeReadFile":[{"command":"check"}]},"custom":[1,{"a":null}]}"#] {
            let merged = try CursorHookConfiguration.merging(Data(original.utf8), command: command)
            XCTAssertTrue(CursorHookConfiguration.containsCeylonHook(merged))
            XCTAssertEqual(try CursorHookConfiguration.merging(merged, command: command), merged)
            XCTAssertEqual(String(decoding: try CursorHookConfiguration.removing(merged), as: UTF8.self), original)
            let moved = try CursorHookConfiguration.merging(merged, command: "'/tmp/Ceylon'" + CursorHookConfiguration.suffix)
            XCTAssertFalse(String(decoding: moved, as: UTF8.self).contains("/Applications/"))
            XCTAssertEqual(String(decoding: try CursorHookConfiguration.removing(moved), as: UTF8.self), original)
        }
        let antigravity = "{\n  \"mine\" : {\"Stop\": []}\n}\n"
        let merged = try AntigravityHookConfiguration.merging(Data(antigravity.utf8), command: "x" + AntigravityHookConfiguration.suffix)
        XCTAssertEqual(try AntigravityHookConfiguration.removing(merged).map { String(decoding: $0, as: UTF8.self) }, antigravity)
    }
}
