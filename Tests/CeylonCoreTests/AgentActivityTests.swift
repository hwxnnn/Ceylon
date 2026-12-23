import XCTest
@testable import CeylonCore

final class AgentActivityTests: XCTestCase {
    func testIdleOpenAgentsDoNotMatch() {
        let configuration = AutomationConfiguration()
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
        // Leaves out any real agent open on this Mac.
        func running() throws -> [RunningProcessInfo] { try ProcessSnapshot.capture().filter { $0.id == process.processIdentifier } }
        let detector = AgentActivityDetector()
        XCTAssertTrue(detector.activeAgents(processes: try running(), applications: []).contains(.codexCLI))
        XCTAssertFalse(detector.activeAgents(processes: try running(), applications: [],
                                             products: [.claudeCode]).contains(.codexCLI))
        let output = try FileHandle(forWritingTo: file)
        try output.seekToEnd()
        try output.write(contentsOf: Data((#"{"type":"event_msg","payload":{"type":"task_complete"}}"# + "\n").utf8))
        try output.close()
        XCTAssertTrue(process.isRunning)
        XCTAssertFalse(detector.activeAgents(processes: try running(), applications: []).contains(.codexCLI))
    }

    private func claudeState(_ record: String) -> Bool? { AgentActivityRecord.working(Data(record.utf8), codex: false) }

    func testClaudeInterruptionEndsTheTurn() {
        XCTAssertEqual(claudeState(#"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#), false)
        XCTAssertEqual(claudeState(#"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#), false)
        XCTAssertEqual(claudeState(#"{"type":"user","message":{"content":"[Request interrupted by user]"}}"#), false)
        XCTAssertEqual(claudeState(#"{"type":"user","message":{"content":[{"type":"tool_result","content":"done"}]}}"#), true)
    }

    func testClaudeLocalCommandsDoNotStartATurn() {
        XCTAssertNil(claudeState(#"{"type":"user","message":{"content":"<command-name>/model</command-name>"}}"#))
        XCTAssertNil(claudeState(#"{"type":"user","message":{"content":"<local-command-stdout>ok</local-command-stdout>"}}"#))
        // Prompt commands and shell input are followed by a model response.
        XCTAssertEqual(claudeState(#"{"type":"user","message":{"content":"<command-message>review</command-message>"}}"#), true)
        XCTAssertEqual(claudeState(#"{"type":"user","message":{"content":"<bash-input>ls</bash-input>"}}"#), true)
    }

    func testClaudeRetriesKeepTheTurnActiveUntilItGivesUp() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let detector = AgentActivityDetector()
        let retrying = Self.working + #"{"type":"system","subtype":"api_error","retryAttempt":1,"maxRetries":10}"# + "\n"
        try Data(retrying.utf8).write(to: file)
        XCTAssertTrue(detector.isWorking(file, codex: false))
        try Data((retrying + #"{"type":"assistant","isApiErrorMessage":true,"message":{"stop_reason":"stop_sequence"}}"# + "\n").utf8).write(to: file)
        XCTAssertFalse(detector.isWorking(file, codex: false))
    }

    func testClaudeProjectNamesReplaceEverythingButASCIILettersAndDigits() {
        XCTAssertEqual(AgentActivityDetector.claudeProjectName(for: "/Users/me/my_app.v2"), "-Users-me-my-app-v2")
        XCTAssertEqual(AgentActivityDetector.claudeProjectName(for: "/tmp/프로젝트"), "-tmp-----")
        XCTAssertEqual(AgentActivityDetector.claudeProjectName(for: "/tmp/프로젝트".decomposedStringWithCanonicalMapping), "-tmp-----")
        XCTAssertEqual(AgentActivityDetector.claudeProjectName(for: "/tmp/é🙂"), "-tmp----")
    }

    private static let working = #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"# + "\n"
    private static let finished = #"{"type":"assistant","message":{"stop_reason":"end_turn"}}"# + "\n"

    /// Runs idle stand-ins for Claude Code in one folder and reports whether its logs (oldest first) count as active.
    private func isClaudeActive(folder: String, processes count: Int, logs: [String]) throws -> Bool {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = root.appendingPathComponent("claude")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        let children = try (0..<count).map { _ in
            let child = Process()
            child.executableURL = binary
            child.arguments = ["30"]
            child.currentDirectoryURL = project
            try child.run()
            return child
        }
        defer { for child in children where child.isRunning { child.terminate(); child.waitUntilExit() } }
        let ids = Set(children.map(\.processIdentifier))
        let running = try ProcessSnapshot.capture().filter { ids.contains($0.id) }
        XCTAssertEqual(running.count, count)
        let path = try XCTUnwrap(ProcessSnapshot.workingDirectory(for: children[0].processIdentifier))
        let projects = root.appendingPathComponent("projects")
        let folder = projects.appendingPathComponent(AgentActivityDetector.claudeProjectName(for: path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, log) in logs.enumerated() {
            let file = folder.appendingPathComponent("\(index).jsonl")
            try Data(log.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index - 20))], ofItemAtPath: file.path)
        }
        return AgentActivityDetector(claudeProjects: projects).activeAgents(processes: running, applications: []).contains(.claudeCLI)
    }

    func testClaudeSessionsSharingAFolderAreAllConsidered() throws {
        XCTAssertTrue(try isClaudeActive(folder: "app", processes: 2, logs: [Self.working, Self.finished]))
        XCTAssertFalse(try isClaudeActive(folder: "app", processes: 2, logs: [Self.finished, Self.finished]))
        // With one process, an older unfinished log was abandoned.
        XCTAssertFalse(try isClaudeActive(folder: "app", processes: 1, logs: [Self.working, Self.finished]))
    }

    func testClaudeInANonASCIIFolderIsDetected() throws {
        XCTAssertTrue(try isClaudeActive(folder: "프로젝트", processes: 1, logs: [Self.working]))
    }
}
