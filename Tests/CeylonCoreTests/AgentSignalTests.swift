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
        for folder in ["opencode", "pi"] {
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
        XCTAssertEqual(Set(installer.installedTools), Set(AgentIntegrationInstaller.Tool.allCases))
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
}
