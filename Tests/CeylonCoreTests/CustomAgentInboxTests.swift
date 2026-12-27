import XCTest
@testable import CeylonCore

final class CustomAgentInboxTests: XCTestCase {
    private var inbox: CustomAgentInbox!

    override func setUp() {
        inbox = CustomAgentInbox(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: inbox.directory) }

    private func received() -> [CustomAgentInbox.Request] {
        var requests: [CustomAgentInbox.Request] = []
        inbox.receive { requests = $0 }
        return requests
    }

    func testRequestsArriveOnceInOrder() throws {
        XCTAssertEqual(received(), [], "The folder doesn't exist until something is added.")
        let sent = (1...5).map { CustomAgentInbox.Request(name: "Agent \($0)", script: "exit 1") }
        for request in sent { _ = try inbox.add(request) }
        XCTAssertEqual(received(), sent)
        XCTAssertEqual(received(), [])
    }

    func testRequestsArePrivateAndDeletedOnlyAfterSaving() throws {
        let file = try inbox.add(.init(name: "Aider", script: "exit 1"))
        let mode = try FileManager.default.attributesOfItem(atPath: inbox.directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        inbox.receive { _ in XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testUnreadableRequestsAreDropped() throws {
        _ = try inbox.add(.init(name: "Aider", script: "exit 1"))
        try Data("{".utf8).write(to: inbox.directory.appendingPathComponent("0.json"))
        XCTAssertEqual(received().map(\.name), ["Aider"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.directory.path), [])
    }

    func testAddingAnAgentAgainReplacesOnlyItsScript() {
        var rules = AutomationConfiguration()
        XCTAssertTrue(rules.setCustomAgent(name: " Aider ", script: "exit 0\r\n"))
        rules.customAgents[0].isEnabled = false
        let id = rules.customAgents[0].id
        XCTAssertTrue(rules.setCustomAgent(name: "aider", script: "exit 1"))
        XCTAssertEqual(rules.customAgents, [CustomAgentRule(id: id, name: "Aider", script: "exit 1", isEnabled: false)])
        XCTAssertTrue(rules.setCustomAgent(name: "Goose", script: "exit 1"))
        XCTAssertEqual(rules.customAgents.map(\.name), ["Aider", "Goose"])
        XCTAssertFalse(rules.setCustomAgent(name: " ", script: "exit 1"))
    }

    func testRenameKeepsNewerScriptAndEnabledState() {
        var rules = AutomationConfiguration()
        let original = CustomAgentRule(name: "Aider", script: "exit 1")
        rules.customAgents = [original]
        var draft = original
        draft.name = "Renamed"
        rules.setCustomAgent(name: "aider", script: "exit 0")
        rules.customAgents[0].isEnabled = false
        XCTAssertNil(rules.saveCustomAgent(draft, original: original))
        XCTAssertEqual(rules.customAgents, [CustomAgentRule(id: original.id, name: "Renamed", script: "exit 0", isEnabled: false)])
    }

    func testConflictingScriptsRequireAChoiceForEachNewVersion() throws {
        var rules = AutomationConfiguration()
        let original = CustomAgentRule(name: "Aider", script: "exit 1")
        rules.customAgents = [original]
        var draft = original
        draft.script = "exit 0"
        draft.name = "Renamed"
        rules.setCustomAgent(name: "Aider", script: "test -e /tmp/active")
        let first = try XCTUnwrap(rules.saveCustomAgent(draft, original: original))
        XCTAssertEqual(rules.customAgents, [first])
        XCTAssertEqual(first.name, original.name)
        rules.setCustomAgent(name: "Aider", script: "test -e /tmp/working")
        let second = try XCTUnwrap(rules.saveCustomAgent(draft, original: first))
        XCTAssertEqual(rules.customAgents, [second])
        var keepingLatest = rules
        var kept = draft
        kept.script = second.script
        XCTAssertNil(keepingLatest.saveCustomAgent(kept, original: second))
        XCTAssertEqual(keepingLatest.customAgents, [kept])
        XCTAssertNil(rules.saveCustomAgent(draft, original: second))
        XCTAssertEqual(rules.customAgents, [draft])
    }

    func testTheSkillMatchesTheApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let skill = try String(contentsOf: root.appendingPathComponent("Skills/ceylon-custom-agent/SKILL.md"), encoding: .utf8)
        XCTAssertTrue(skill.hasPrefix("---\nname: ceylon-custom-agent\ndescription: "), "The name must match the folder.")
        for product in AgentProduct.allCases { XCTAssertTrue(skill.contains(product.title), "Missing \(product.title)") }
        XCTAssertTrue(skill.contains("every \(Int(CustomAgentScript.interval)) seconds and stops it after \(Int(CustomAgentScript.timeout))"))
    }
}
