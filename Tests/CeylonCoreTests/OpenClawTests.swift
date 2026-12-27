import XCTest
@testable import CeylonCore

final class OpenClawTests: XCTestCase {
    private var home: URL!
    private let entry = #"{"enabled":true}"#

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    // MARK: Settings file

    func testTheEntryIsAddedWithoutTouchingTheRestAndComesOutAgain() throws {
        let cases = [
            // Written by OpenClaw's setup.
            ("{\n  \"gateway\": {\n    \"port\": 18789\n  }\n}\n",
             "{\n  \"gateway\": {\n    \"port\": 18789\n  },\n  \"plugins\": {\"entries\":{\"ceylon-activity\":\(entry)}}\n}\n"),
            // Edited by hand.
            ("// Mine\n{\n  agents: { defaults: { workspace: '~/claw', }, }, // keep\n  /* later */\n}",
             "// Mine\n{\n  agents: { defaults: { workspace: '~/claw', }, }, // keep\n  \"plugins\": {\"entries\":{\"ceylon-activity\":\(entry)}},\n  /* later */\n}"),
            ("{ plugins: { allow: [\"a\"], entries: { a: { enabled: true, }, 'b-c': {} } }, x: +.5 }",
             "{ plugins: { allow: [\"a\"], entries: { a: { enabled: true, }, 'b-c': {}, \"ceylon-activity\": \(entry) } }, x: +.5 }"),
            ("{\n  plugins: {\n    entries: {\n      a: {}, // chat\n    },\n  },\n}",
             "{\n  plugins: {\n    entries: {\n      a: {}, // chat\n      \"ceylon-activity\": \(entry),\n    },\n  },\n}"),
            ("{\n  plugins: {\n    entries: {\n      a: {} // chat\n    }\n  }\n}",
             "{\n  plugins: {\n    entries: {\n      a: {}, // chat\n      \"ceylon-activity\": \(entry)\n    }\n  }\n}"),
            // Other parts can be in files of their own.
            ("{ $include: './base.json5', plugins: { $include: './plugins.json5' } }",
             "{ $include: './base.json5', plugins: { $include: './plugins.json5', \"entries\": {\"ceylon-activity\":\(entry)} } }")
        ]
        for (original, expected) in cases {
            let enabled = try OpenClawConfiguration.enabling(Data(original.utf8))
            XCTAssertEqual(String(decoding: enabled, as: UTF8.self), expected)
            XCTAssertTrue(OpenClawConfiguration.containsCeylonEntry(enabled))
            XCTAssertFalse(OpenClawConfiguration.containsCeylonEntry(Data(original.utf8)))
            XCTAssertEqual(try OpenClawConfiguration.enabling(enabled), enabled)
            XCTAssertEqual(String(decoding: try OpenClawConfiguration.removing(enabled), as: UTF8.self), original)
            XCTAssertEqual(try OpenClawConfiguration.removing(Data(original.utf8)), Data(original.utf8))
        }
    }

    func testAnEntryTurnedOffByTheUserStaysOff() throws {
        let original = Data("{ plugins: { entries: { 'ceylon-activity': { enabled: false } } } }".utf8)
        XCTAssertEqual(try OpenClawConfiguration.enabling(original), original)
        XCTAssertFalse(String(decoding: try OpenClawConfiguration.removing(original), as: UTF8.self).contains("ceylon"))
        // Settings would otherwise keep asking to install it.
        try write(String(decoding: original, as: UTF8.self), to: ".openclaw/openclaw.json")
        try installer().install()
        XCTAssertEqual(installer().installedTools, [.openClaw])
        XCTAssertTrue(installer().openClawPolicyBlocked)
    }

    func testCommentsInOtherwiseEmptySectionsAreKept() throws {
        let original = "{\n  plugins: {\n    // none yet\n  }\n}"
        let enabled = try OpenClawConfiguration.enabling(Data(original.utf8))
        XCTAssertTrue(OpenClawConfiguration.containsCeylonEntry(enabled))
        XCTAssertTrue(String(decoding: try OpenClawConfiguration.removing(enabled), as: UTF8.self).contains("// none yet"))
        for empty in ["{}", "{ plugins: {} }", "{ plugins: { entries: {} } }", "{ // nothing\n}"] {
            let enabled = try OpenClawConfiguration.enabling(Data(empty.utf8))
            XCTAssertTrue(OpenClawConfiguration.containsCeylonEntry(enabled), empty)
            XCTAssertFalse(String(decoding: try OpenClawConfiguration.removing(enabled), as: UTF8.self).contains("ceylon"), empty)
        }
    }

    func testNothingEndsUpInsideACommentWhenTheEntryIsRemoved() throws {
        for (original, expected) in [("{ // mine\n  plugins: {}, gateway: { port: 1 } }", "{ // mine\n   gateway: { port: 1 } }"),
                                     ("{ // mine\n  plugins: {} }", "{ // mine\n   }"),
                                     ("{ a: 1, // mine\n  plugins: {} }", "{ a: 1 // mine\n   }")] {
            let enabled = try OpenClawConfiguration.enabling(Data(original.utf8))
            XCTAssertEqual(String(decoding: try OpenClawConfiguration.removing(enabled), as: UTF8.self), expected)
        }
    }

    func testAnUnexpectedSettingsFileIsRefused() {
        for invalid in ["", "[]", "{", "{ plugins: [] }", "{ plugins: { entries: true } }"] {
            XCTAssertThrowsError(try OpenClawConfiguration.enabling(Data(invalid.utf8)), invalid)
            XCTAssertFalse(OpenClawConfiguration.containsCeylonEntry(Data(invalid.utf8)))
            XCTAssertFalse(OpenClawConfiguration.hasRemnants(Data(invalid.utf8)))
        }
        XCTAssertTrue(OpenClawConfiguration.hasRemnants(Data("{ plugins: ['ceylon-activity'] }".utf8)))
    }

    // MARK: Installation

    private func installer(_ environment: [String: String] = [:]) -> AgentIntegrationInstaller {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AgentIntegrations")
        return AgentIntegrationInstaller(home: home, resources: resources,
                                         executable: URL(fileURLWithPath: "/Applications/Ceylon.app/Contents/MacOS/Ceylon"), environment: environment)
    }

    @discardableResult
    private func write(_ text: String, to path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func read(_ path: String) -> String? { try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }

    func testThePluginInstallsAndUninstallsCleanly() throws {
        let original = "{\n  // mine\n  gateway: { port: 18789 },\n}\n"
        let settings = try write(original, to: ".openclaw/openclaw.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
        try write("export default {}", to: ".openclaw/extensions/other/index.js")
        let installer = installer()
        XCTAssertEqual(installer.availableTools, [.openClaw])
        XCTAssertEqual(installer.installedTools, [])
        try installer.install()
        let installed = read(".openclaw/openclaw.json")
        try installer.install()
        XCTAssertEqual(read(".openclaw/openclaw.json"), installed)
        XCTAssertEqual(installer.installedTools, [.openClaw])
        for (file, source) in [("index.js", "openclaw.js"), ("openclaw.plugin.json", "openclaw.plugin.json")] {
            XCTAssertEqual(read(".openclaw/extensions/ceylon-activity/\(file)"),
                           try String(contentsOf: installer.resources.appendingPathComponent(source), encoding: .utf8))
        }
        XCTAssertEqual(read(".openclaw/openclaw.json.ceylon-backup"), original)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: settings.path)[.posixPermissions] as? Int, 0o600)

        try installer.uninstall()
        XCTAssertEqual(read(".openclaw/openclaw.json"), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(".openclaw/extensions").path), ["other"])
        XCTAssertEqual(installer.installedTools, [])
        try installer.uninstall()
    }

    func testAPolicyThatBlocksThePluginIsReportedAndKept() throws {
        let policies = [
            // Every plugin loads unless something here says otherwise.
            ("{}", false), ("{ plugins: { enabled: true, allow: [], deny: ['other'] } }", false),
            ("{ plugins: { allow: ['other'] } }", true), ("{ plugins: { allow: ['other', 'ceylon-activity'] } }", false),
            ("{ plugins: { deny: ['ceylon-activity'] } }", true),
            ("{ plugins: { allow: ['ceylon-activity'], deny: ['ceylon-activity'] } }", true),
            ("{ plugins: { enabled: false } }", true), ("{ plugins: { enabled: false, allow: ['ceylon-activity'] } }", true),
            // OpenClaw trims these, ignores their case, and skips blank ones.
            ("{ plugins: { allow: [' Ceylon-Activity '] } }", false), ("{ plugins: { deny: ['CEYLON-ACTIVITY'] } }", true),
            ("{ plugins: { allow: ['', ' '] } }", false)
        ]
        XCTAssertFalse(installer().openClawPolicyBlocked)
        for (settings, isBlocked) in policies {
            try write(settings, to: ".openclaw/openclaw.json")
            XCTAssertEqual(installer().openClawPolicyBlocked, isBlocked, settings)
            try installer().install()
            XCTAssertEqual(installer().installedTools, [.openClaw], settings)
            XCTAssertEqual(installer().openClawPolicyBlocked, isBlocked, settings)
            try installer().uninstall()
            XCTAssertFalse(installer().hasPluginRemnants, settings)
            if settings != "{}" { XCTAssertEqual(read(".openclaw/openclaw.json"), settings) }
        }
    }

    func testRemovalCanBeTriedAgainOnceTheSettingsAreRepaired() throws {
        let original = "{\n  gateway: { port: 18789 },\n}\n"
        let folder = ".openclaw/extensions/ceylon-activity"
        for hasFiles in [true, false] {
            try write(original, to: ".openclaw/openclaw.json")
            XCTAssertFalse(installer().hasPluginRemnants)
            try installer().install()
            let installed = try XCTUnwrap(read(".openclaw/openclaw.json"))
            if !hasFiles { try FileManager.default.removeItem(at: home.appendingPathComponent(folder)) }
            try write(installed + "!", to: ".openclaw/openclaw.json")
            // The second time is after reopening Ceylon.
            for _ in 1...2 {
                XCTAssertThrowsError(try installer().uninstall()) { XCTAssertTrue($0.localizedDescription.contains("OpenClaw")) }
                XCTAssertEqual(installer().installedTools, [])
                XCTAssertTrue(installer().hasPluginRemnants)
                XCTAssertEqual(read(".openclaw/openclaw.json"), installed + "!")
                XCTAssertEqual(read(folder + "/index.js") != nil && read(folder + "/openclaw.plugin.json") != nil, hasFiles)
            }
            try write(installed, to: ".openclaw/openclaw.json")
            XCTAssertTrue(installer().hasPluginRemnants)
            try installer().uninstall()
            XCTAssertFalse(installer().hasPluginRemnants)
            XCTAssertEqual(read(".openclaw/openclaw.json"), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(folder).path))
            // A malformed file without Ceylon's entry isn't Ceylon's to report.
            try write(original + "!", to: ".openclaw/openclaw.json")
            XCTAssertFalse(installer().hasPluginRemnants)
            try installer().uninstall()
        }
    }

    func testALinkedPluginThatStillLoadsIsReported() throws {
        let manager = FileManager.default
        try write("{}", to: ".openclaw/openclaw.json")
        try installer().install()
        let folder = installer().file(for: .openClaw).deletingLastPathComponent()
        let moved = home.appendingPathComponent("dotfiles")
        try manager.moveItem(at: folder, to: moved)
        try manager.createSymbolicLink(at: folder, withDestinationURL: moved)
        let settings = read(".openclaw/openclaw.json")
        XCTAssertEqual(installer().installedTools, [.openClaw])
        XCTAssertTrue(installer().hasPluginRemnants)
        XCTAssertThrowsError(try installer().uninstall()) { XCTAssertTrue($0.localizedDescription.contains(folder.path)) }
        XCTAssertNotNil(read("dotfiles/index.js"))
        XCTAssertEqual(read(".openclaw/openclaw.json"), settings)
        try manager.removeItem(at: folder)
        try installer().uninstall()
        XCTAssertFalse(installer().hasPluginRemnants)
        XCTAssertNotNil(read("dotfiles/index.js"))
    }

    func testAnUnfinishedSetupIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".openclaw"), withIntermediateDirectories: true)
        XCTAssertEqual(installer().availableTools, [])
        try installer().install()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(".openclaw").path), [])
    }

    func testThingsThatAreNotCeylonsAreLeftAlone() throws {
        let settings = "{ plugins: { entries: { 'ceylon-activity': { enabled: true } } } }"
        try write(settings, to: ".openclaw/openclaw.json")
        try write("// Someone else's", to: ".openclaw/extensions/ceylon-activity/index.js")
        XCTAssertThrowsError(try installer().install())
        XCTAssertEqual(installer().installedTools, [])
        XCTAssertFalse(installer().hasPluginRemnants)
        try installer().uninstall()
        XCTAssertEqual(read(".openclaw/openclaw.json"), settings)
        XCTAssertEqual(read(".openclaw/extensions/ceylon-activity/index.js"), "// Someone else's")
        // Without the plugin's files, only the entry is left to remove.
        try FileManager.default.removeItem(at: home.appendingPathComponent(".openclaw/extensions"))
        try installer().uninstall()
        XCTAssertEqual(read(".openclaw/openclaw.json")?.contains("ceylon"), false)
    }

    func testAnUnusableSettingsFileIsReportedAndKept() throws {
        try write("{ plugins: [] }", to: ".openclaw/openclaw.json")
        XCTAssertThrowsError(try installer().install()) { XCTAssertTrue($0.localizedDescription.contains("OpenClaw")) }
        XCTAssertEqual(read(".openclaw/openclaw.json"), "{ plugins: [] }")
        XCTAssertEqual(installer().installedTools, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer().file(for: .openClaw).deletingLastPathComponent().path))
    }

    func testAPluginWithADifferentEntryPointIsLeftAlone() throws {
        let folder = ".openclaw/extensions/ceylon-activity/"
        let settings = "{plugins:{entries:{'ceylon-activity':{enabled:false}}}}"
        try write(settings, to: ".openclaw/openclaw.json")
        try write("export default {}", to: folder + "index.ts")
        try write(#"{"id":"other"}"#, to: folder + "openclaw.plugin.json")
        XCTAssertThrowsError(try installer().install())
        XCTAssertFalse(installer().hasPluginRemnants)
        try installer().uninstall()
        XCTAssertNil(read(folder + "index.js"))
        XCTAssertEqual(read(folder + "openclaw.plugin.json"), #"{"id":"other"}"#)
        XCTAssertEqual(read(folder + "index.ts"), "export default {}")
        XCTAssertEqual(read(".openclaw/openclaw.json"), settings)
    }

    func testUninstallPreservesExtraFilesAndAReplacedManifest() throws {
        let folder = ".openclaw/extensions/ceylon-activity/"
        try write("{}", to: ".openclaw/openclaw.json")
        try installer().install()
        try write("notes", to: folder + "notes.txt")
        try installer().install()
        try write("user manifest", to: folder + "openclaw.plugin.json")
        XCTAssertThrowsError(try installer().install())
        try installer().uninstall()
        XCTAssertFalse(installer().hasPluginRemnants)
        XCTAssertNil(read(folder + "index.js"))
        XCTAssertEqual(read(folder + "openclaw.plugin.json"), "user manifest")
        XCTAssertEqual(read(folder + "notes.txt"), "notes")
        let settings = try Data(contentsOf: installer().openClawSettings)
        XCTAssertTrue((try JSONSerialization.jsonObject(with: settings) as? [String: Any])?.isEmpty == true)
    }

    func testAPluginFolderLinkDoesNotRedirectInstallationOrRemoval() throws {
        let manager = FileManager.default
        try write("{}", to: ".openclaw/openclaw.json")
        let folder = installer().file(for: .openClaw).deletingLastPathComponent()
        let original = AgentIntegrationInstaller.adapterHeader + " linked file"
        let destination = try write(original, to: "other/index.js").deletingLastPathComponent()
        try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: folder, withDestinationURL: destination)
        XCTAssertThrowsError(try installer().install())
        XCTAssertFalse(installer().hasPluginRemnants)
        try installer().uninstall()
        XCTAssertEqual(read("other/index.js"), original)
        XCTAssertNil(read("other/openclaw.plugin.json"))
        XCTAssertEqual(read(".openclaw/openclaw.json"), "{}")
    }

    func testRemovalCleansUpAnOrphanedManifest() throws {
        try write("{}", to: ".openclaw/openclaw.json")
        try installer().install()
        let index = installer().file(for: .openClaw)
        try FileManager.default.removeItem(at: index)
        XCTAssertTrue(installer().hasPluginRemnants)
        try installer().uninstall()
        XCTAssertFalse(installer().hasPluginRemnants)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.deletingLastPathComponent().path))
        XCTAssertFalse(OpenClawConfiguration.containsCeylonEntry(try Data(contentsOf: installer().openClawSettings)))
    }

    func testFailedSettingsWriteRollsBackNewAndUpdatedFiles() throws {
        let manager = FileManager.default
        let settings = try write("{}", to: "dotfiles/openclaw.json")
        let folder = ".openclaw/extensions/ceylon-activity/"
        try manager.createDirectory(at: home.appendingPathComponent(".openclaw"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: installer().openClawSettings, withDestinationURL: settings)
        let parent = settings.deletingLastPathComponent().path
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }
        try XCTSkipIf(manager.isWritableFile(atPath: parent), "This account can write to a read-only directory.")
        XCTAssertThrowsError(try installer().install())
        XCTAssertFalse(manager.fileExists(atPath: home.appendingPathComponent(folder).path))
        let old = AgentIntegrationInstaller.adapterHeader + " previous version"
        try write(old, to: folder + "index.js")
        XCTAssertThrowsError(try installer().install())
        XCTAssertEqual(read(folder + "index.js"), old)
        XCTAssertNil(read(folder + "openclaw.plugin.json"))
        XCTAssertNil(read(".openclaw/openclaw.json.ceylon-backup"))
        XCTAssertEqual(read("dotfiles/openclaw.json"), "{}")
        let type = try manager.attributesOfItem(atPath: installer().openClawSettings.path)[.type] as? FileAttributeType
        XCTAssertEqual(type, .typeSymbolicLink)
    }

    func testFoldersFromTheEnvironmentAreUsed() throws {
        try write("{}", to: "state/openclaw.json")
        let moved = installer(["OPENCLAW_STATE_DIR": home.appendingPathComponent("state").path])
        XCTAssertEqual(moved.availableTools, [.openClaw])
        try moved.install()
        XCTAssertEqual(moved.installedTools, [.openClaw])
        XCTAssertNotNil(read("state/extensions/ceylon-activity/index.js"))

        try write("{}", to: "settings/mine.json5")
        let settings = home.appendingPathComponent("settings/mine.json5").path
        let split = installer(["OPENCLAW_STATE_DIR": home.appendingPathComponent("other").path, "OPENCLAW_CONFIG_PATH": settings])
        XCTAssertEqual(split.availableTools, [])
        try FileManager.default.createDirectory(at: home.appendingPathComponent("other"), withIntermediateDirectories: true)
        try split.install()
        XCTAssertEqual(split.installedTools, [.openClaw])
        XCTAssertNotNil(read("other/extensions/ceylon-activity/index.js"))
        XCTAssertEqual(read("settings/mine.json5")?.contains("ceylon-activity"), true)
    }

    // MARK: Processes and signals

    private func agent(_ path: String, _ arguments: String...) -> CodingAgent? {
        RunningProcessInfo(id: 10, parentID: 1, executablePath: path, arguments: arguments).codingAgent
    }

    func testItsProcessesAreRecognized() {
        let node = "/opt/homebrew/bin/node", package = "/opt/homebrew/lib/node_modules/openclaw"
        XCTAssertEqual(agent(node, "node", "/opt/homebrew/bin/openclaw", "gateway"), .openClaw)
        XCTAssertEqual(agent(node, "openclaw", "", ""), .openClaw, "Its commands replace their arguments with their name.")
        XCTAssertEqual(agent(node, node, "\(package)/dist/index.js", "gateway", "--port", "18789"), .openClaw)
        XCTAssertEqual(agent(node, "node", "\(package)/dist/entry.js", "agent"), .openClaw)
        let runtime = "/Applications/OpenClaw.app/Contents/Resources/runtime"
        XCTAssertEqual(agent("\(runtime)/bin/bun", "bun", "\(runtime)/openclaw.mjs", "gateway", "run"), .openClaw)

        XCTAssertNil(agent(node, "node", "\(package)/dist/agents/search.worker.js"))
        XCTAssertNil(agent(node, "node", "\(package)/dist/extensions/one/index.js"))
        XCTAssertNil(agent(node, "node", "/srv/site/dist/index.js", "openclaw"))
        XCTAssertNil(agent("/usr/bin/tail", "tail", "-f", "/tmp/openclaw/openclaw.log"))
    }

    func testItsSignalsCountWhileItKeepsRenewingThem() throws {
        let store = AgentSignalStore(directory: home)
        let gateway = RunningProcessInfo(id: 10, parentID: 1, executablePath: "/opt/homebrew/bin/node", arguments: ["node", "/opt/homebrew/bin/openclaw", "gateway"])
        try store.write(AgentSignal(family: "openclaw", session: "one", pid: 10, startedAt: 900, updatedAt: 1_000, working: true))
        func active(at time: TimeInterval, _ processes: [RunningProcessInfo]) -> Set<CodingAgent> {
            store.activeAgents(processes: processes, applications: [], now: Date(timeIntervalSince1970: time), startTime: { _ in 900 })
        }
        XCTAssertEqual(active(at: 1_030, [gateway]), [.openClaw])
        XCTAssertEqual(active(at: 1_036, [gateway]), [])
        XCTAssertEqual(active(at: 1_030, [RunningProcessInfo(id: 10, parentID: 1, executablePath: "/bin/node", arguments: ["node", "server.js"])]), [])
    }
}
