import XCTest
@testable import CeylonCore

final class AgentActivityTests: XCTestCase {
    func testIdleOpenAgentsDoNotMatch() {
        var configuration = AutomationConfiguration()
        configuration.isEnabled = true
        let app = RunningApplicationInfo(processID: 10, bundleIdentifier: "com.openai.codex", path: "/Applications/Codex.app")
        let cli = RunningProcessInfo(id: 11, parentID: 1, executablePath: "/bin/codex", arguments: ["codex"])
        XCTAssertTrue(AutomationMatcher.matches(configuration: configuration, applications: [app], processes: [cli]).isEmpty)
        XCTAssertEqual(AutomationMatcher.matches(configuration: configuration, applications: [app], processes: [cli], activeAgents: [.codexDesktop]).count, 1)
    }

    func testCodexLifecycleAndInputWait() throws {
        for (event, expected) in [("task_started", true), ("task_complete", false), ("turn_aborted", false), ("exec_approval_request", false)] {
            let data = try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": ["type": event]])
            XCTAssertEqual(AgentActivityRecord.working(data, codex: true), expected)
        }
        XCTAssertEqual(AgentActivityRecord.working(Data(#"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input"}}"#.utf8), codex: true), false)
        XCTAssertNil(AgentActivityRecord.working(Data(#"{"type":"event_msg","payload":{"type":"token_count"}}"#.utf8), codex: true))
    }

    func testClaudeLifecycleAndQuestionWait() {
        XCTAssertEqual(AgentActivityRecord.working(Data(#"{"type":"user","message":{"content":"hello"}}"#.utf8), codex: false), true)
        XCTAssertEqual(AgentActivityRecord.working(Data(#"{"type":"assistant","message":{"stop_reason":"end_turn"}}"#.utf8), codex: false), false)
        XCTAssertEqual(AgentActivityRecord.working(Data(#"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#.utf8), codex: false), true)
        XCTAssertEqual(AgentActivityRecord.working(Data(#"{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"AskUserQuestion"}]}}"#.utf8), codex: false), false)
    }

    func testCompletedFileAndPartialWritesAreNotActive() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("session.jsonl")
        let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"# + "\n"
        let completed = #"{"type":"event_msg","payload":{"type":"task_complete"}}"# + "\n"
        let detector = AgentActivityDetector()
        try Data(started.utf8).write(to: file)
        XCTAssertTrue(detector.isWorking(file, codex: true))
        try Data((started + completed).utf8).write(to: file)
        XCTAssertFalse(detector.isWorking(file, codex: true))
        try Data((started + completed + started.dropLast(5)).utf8).write(to: file)
        XCTAssertFalse(detector.isWorking(file, codex: true))
        try Data((started + completed + started).utf8).write(to: file)
        XCTAssertTrue(detector.isWorking(file, codex: true))
    }

    func testLiveSessionEndsWhileCLIStaysOpen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = directory.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("codex")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let file = sessions.appendingPathComponent("test.jsonl")
        try Data((#"{"type":"event_msg","payload":{"type":"task_started"}}"# + "\n").utf8).write(to: file)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["30"]
        process.standardInput = input
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        let detector = AgentActivityDetector()
        XCTAssertTrue(detector.activeAgents(processes: try ProcessSnapshot.capture(), applications: []).contains(.codexCLI))
        let output = try FileHandle(forWritingTo: file)
        try output.seekToEnd()
        try output.write(contentsOf: Data((#"{"type":"event_msg","payload":{"type":"task_complete"}}"# + "\n").utf8))
        try output.close()
        XCTAssertTrue(process.isRunning)
        XCTAssertFalse(detector.activeAgents(processes: try ProcessSnapshot.capture(), applications: []).contains(.codexCLI))
    }
}
