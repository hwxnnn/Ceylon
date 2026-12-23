import XCTest
@testable import CeylonCore

final class AgentInstallationTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func installed(path: String = "", apps: [String: [URL]] = [:]) -> Set<AgentProduct> {
        AgentInstallation(home: home, environment: ["PATH": path], systemDirectories: [], applicationDirectories: [],
                          applicationURLs: { apps[$0] ?? [] }).installedProducts
    }

    private func addFolder(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func addCommand(_ path: String, permissions: Int = 0o755) throws {
        let url = home.appendingPathComponent(path)
        _ = try addFolder((path as NSString).deletingLastPathComponent)
        try Data("#!/bin/sh".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    func testLeftoverConfigurationFoldersDoNotCount() throws {
        for folder in [".cursor", ".codex", ".claude", ".config/opencode", ".pi/agent", ".gemini/config"] { _ = try addFolder(folder) }
        XCTAssertEqual(installed(), [])
    }

    func testFindsCommandsInUsualVersionedAndPathFolders() throws {
        try addCommand(".local/bin/claude")
        try addCommand(".nvm/versions/node/v24.1.0/bin/codex")
        try addCommand("custom/pi")
        XCTAssertEqual(installed(), [.claudeCode, .codex])
        XCTAssertEqual(installed(path: "relative:" + home.appendingPathComponent("custom").path), [.claudeCode, .codex, .pi])
    }

    func testIgnoresBrokenLinksFoldersAndUnrunnableFiles() throws {
        let bin = try addFolder(".local/bin")
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("cursor-agent"), withDestinationURL: home.appendingPathComponent("gone"))
        _ = try addFolder(".local/bin/pi")
        try addCommand(".local/bin/codex", permissions: 0o644)
        XCTAssertEqual(installed(), [])
    }

    func testFindsAppsButNotTrashedOrDeletedOnes() throws {
        let app = try addFolder("Apps/OpenCode.app")
        let trashed = try addFolder(".Trash/Claude.app")
        _ = try addFolder("Applications/Antigravity IDE.app")
        XCTAssertEqual(installed(apps: ["ai.opencode.desktop": [app], "com.anthropic.claudefordesktop": [trashed],
                                        "com.openai.codex": [home.appendingPathComponent("Deleted.app")]]), [.openCode, .antigravity])
        XCTAssertEqual(installed(apps: ["com.anthropic.claudefordesktop": [trashed, app]]), [.claudeCode, .antigravity])
    }
}
