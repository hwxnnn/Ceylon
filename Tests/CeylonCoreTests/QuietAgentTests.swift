import XCTest
@testable import CeylonCore

/// An agent's log goes quiet both during a long command and at an approval prompt. Only the first is work.
final class QuietAgentTests: XCTestCase {
    private var root: URL!
    private var children: [Process] = []

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        for child in children where child.isRunning { child.terminate(); child.waitUntilExit() }
        try? FileManager.default.removeItem(at: root)
    }

    /// A shell under the agent's name. With a command, it runs one as its child, as the agents do.
    private func start(_ name: String, command: String?, input: URL? = nil) throws -> Process {
        let binary = root.appendingPathComponent(name)
        try FileManager.default.copyItem(atPath: "/bin/bash", toPath: binary.path)
        let child = Process()
        child.executableURL = binary
        let idle = root.appendingPathComponent("idle").path
        mkfifo(idle, 0o600)
        child.arguments = ["-c", command.map { "\($0) & trap 'kill $!' TERM; wait" } ?? "exec 8<>'\(idle)'; read -t 60 line <&8"]
        child.currentDirectoryURL = root
        if let input { child.standardInput = try FileHandle(forReadingFrom: input) }
        try child.run()
        children.append(child)
        return child
    }

    private func family(of child: Process) throws -> [RunningProcessInfo] {
        try ProcessSnapshot.capture().filter { $0.id == child.processIdentifier || $0.parentID == child.processIdentifier }
    }

    private func stamp(_ secondsAgo: TimeInterval) -> String { Date(timeIntervalSinceNow: -secondsAgo).ISO8601Format() }

    private func write(_ lines: [String], to file: URL, quietFor age: TimeInterval) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
    }

    private func toolUse(_ id: String, _ secondsAgo: TimeInterval, message: String = "m1") -> String {
        #"{"type":"assistant","timestamp":"\#(stamp(secondsAgo))","message":{"id":"\#(message)","stop_reason":"tool_use","content":[{"type":"tool_use","id":"\#(id)","name":"Bash"}]}}"#
    }
    private func toolResult(_ id: String, _ secondsAgo: TimeInterval) -> String {
        #"{"type":"user","timestamp":"\#(stamp(secondsAgo))","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)"}]}}"#
    }

    func testClaudeStaysActiveOnlyWhileACommandRuns() throws {
        let projects = root.appendingPathComponent("projects")
        let detector = AgentActivityDetector(claudeProjects: projects)
        let claude = try start("claude", command: "/bin/sleep 60")
        let folder = try XCTUnwrap(ProcessSnapshot.workingDirectory(for: claude.processIdentifier))
        let session = projects.appendingPathComponent(AgentActivityDetector.claudeProjectName(for: folder)).appendingPathComponent("s1.jsonl")
        usleep(6_000_000) // Commands count once they've run for a few seconds.
        func isActive(_ lines: [String], quietFor age: TimeInterval) throws -> Bool {
            try write(lines, to: session, quietFor: age)
            return detector.activeAgents(processes: try family(of: claude), applications: [], products: [.claudeCode]).contains(.claudeCLI)
        }
        XCTAssertTrue(try isActive([toolUse("a", 700)], quietFor: 700), "A command quiet for over five minutes stopped counting.")
        XCTAssertTrue(try isActive([toolUse("a", 700), toolUse("b", 699), toolResult("b", 650)], quietFor: 650), "One of two parallel commands is still running.")
        XCTAssertFalse(try isActive([toolUse("a", 700), toolResult("a", 650)], quietFor: 650), "An old log with nothing pending was abandoned.")
        XCTAssertFalse(try isActive([toolUse("old", 900, message: "m0"), toolUse("a", 700), toolResult("a", 650)], quietFor: 650), "Only the last message can be pending.")
        XCTAssertTrue(try isActive([toolUse("a", 100)], quietFor: 100))

        // At an approval prompt there is no command, only processes from before it, such as an MCP server.
        let future = Date(timeIntervalSinceNow: 5).ISO8601Format()
        let asking = toolUse("a", 0).replacingOccurrences(of: #""timestamp":"[^"]*""#, with: #""timestamp":"\#(future)""#, options: .regularExpression)
        XCTAssertFalse(try isActive([asking], quietFor: 400), "An approval prompt held the Mac awake.")

        let subagent = session.deletingPathExtension().appendingPathComponent("subagents/agent-1.jsonl")
        try write([toolUse("x", 5)], to: subagent, quietFor: 5)
        XCTAssertTrue(try isActive([asking], quietFor: 400), "A working subagent didn't count.")
        try write([toolUse("x", 400)], to: subagent, quietFor: 400)
        XCTAssertFalse(try isActive([asking], quietFor: 400), "A quiet subagent counted.")
    }

    func testCodexApprovalPromptsStopCounting() throws {
        let log = root.appendingPathComponent("sessions/rollout.jsonl")
        func turn(policy: String, pending: Bool) -> [String] {
            [#"{"type":"event_msg","timestamp":"\#(stamp(700))","payload":{"type":"task_started"}}"#,
             #"{"type":"turn_context","payload":{"approval_policy":"\#(policy)"}}"#,
             #"{"type":"response_item","payload":{"type":"custom_tool_call","name":"exec","call_id":"c1"}}"#]
                + (pending ? [] : [#"{"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"c1"}}"#])
        }
        try write(turn(policy: "on-request", pending: true), to: log, quietFor: 400)
        let detector = AgentActivityDetector()
        let waiting = try start("codex", command: nil, input: log)
        usleep(300_000)
        func isActive(_ child: Process) throws -> Bool {
            detector.activeAgents(processes: try family(of: child), applications: [], products: [.codex]).contains(.codexCLI)
        }
        XCTAssertFalse(try isActive(waiting), "An unanswered approval held the Mac awake.")
        try rewrite(log, turn(policy: "on-request", pending: true), quietFor: 100)
        XCTAssertTrue(try isActive(waiting), "A recent call may be running.")
        try rewrite(log, turn(policy: "on-request", pending: false), quietFor: 400)
        XCTAssertTrue(try isActive(waiting), "Codex was thinking, not asking.")
        try rewrite(log, turn(policy: "never", pending: true), quietFor: 400)
        XCTAssertTrue(try isActive(waiting), "Codex never asks under this policy.")
        waiting.terminate()

        try rewrite(log, turn(policy: "on-request", pending: true), quietFor: 400)
        try FileManager.default.removeItem(at: root.appendingPathComponent("codex"))
        let running = try start("codex", command: "/bin/sleep 60", input: log)
        usleep(6_000_000)
        XCTAssertTrue(try isActive(running), "A long command stopped counting.")
    }

    /// Keeps the file that the stand-in has open.
    private func rewrite(_ file: URL, _ lines: [String], quietFor age: TimeInterval) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
    }

    func testClaudeStatusFileDecidesWhenThereIsOne() throws {
        let projects = root.appendingPathComponent("projects")
        let detector = AgentActivityDetector(claudeProjects: projects)
        let claude = try start("claude", command: nil)
        let folder = try XCTUnwrap(ProcessSnapshot.workingDirectory(for: claude.processIdentifier))
        let session = projects.appendingPathComponent(AgentActivityDetector.claudeProjectName(for: folder)).appendingPathComponent("s1.jsonl")
        let status = root.appendingPathComponent("sessions/\(claude.processIdentifier).json")
        func isActive(_ value: String?, startedAt: Date = Date()) throws -> Bool {
            var record: [String: Any] = ["pid": claude.processIdentifier, "startedAt": startedAt.timeIntervalSince1970 * 1_000]
            record["status"] = value
            try JSONSerialization.data(withJSONObject: record).write(to: status)
            return detector.activeAgents(processes: try family(of: claude), applications: [], products: [.claudeCode]).contains(.claudeCLI)
        }
        // The log looks busy, as it does at an approval prompt.
        try write([toolUse("a", 5)], to: session, quietFor: 5)
        for value in ["waiting", "idle", "shell"] { XCTAssertFalse(try isActive(value), "\(value) counted as working.") }
        XCTAssertTrue(try isActive("busy"))
        // Without a usable status, the log decides.
        XCTAssertTrue(try isActive(nil))
        XCTAssertTrue(try isActive("a-later-status"))
        XCTAssertTrue(try isActive("idle", startedAt: Date(timeIntervalSinceNow: -3_600)), "A file from an earlier process was used.")
        // Another session's newer log doesn't hide this one, and a long silence doesn't end it.
        try write([#"{"type":"assistant","message":{"stop_reason":"end_turn"}}"#], to: session, quietFor: 900)
        XCTAssertTrue(try isActive("busy"))
        XCTAssertFalse(try isActive(nil))
    }

    func testCodexHelpersStartedWithTheTurnAreNotCommands() throws {
        let log = root.appendingPathComponent("sessions/rollout.jsonl")
        try Data().write(to: log)
        let codex = try start("codex", command: "/bin/sleep 60", input: log)
        usleep(6_000_000)
        func isActive(callAgo age: TimeInterval) throws -> Bool {
            try rewrite(log, [#"{"type":"event_msg","timestamp":"\#(stamp(700))","payload":{"type":"task_started"}}"#,
                              #"{"type":"turn_context","payload":{"approval_policy":"on-request"}}"#,
                              #"{"type":"response_item","timestamp":"\#(stamp(age))","payload":{"type":"custom_tool_call","name":"exec","call_id":"c1"}}"#],
                        quietFor: 400)
            return AgentActivityDetector().activeAgents(processes: try family(of: codex), applications: [], products: [.codex]).contains(.codexCLI)
        }
        XCTAssertTrue(try isActive(callAgo: 600), "The call's own command didn't count.")
        XCTAssertFalse(try isActive(callAgo: 0), "A server started before the call held the Mac awake.")
    }

    func testAgentsUpdatedWhileRunningAreStillRecognized() throws {
        let claude = try start("claude", command: nil)
        usleep(300_000)
        try FileManager.default.removeItem(at: root.appendingPathComponent("claude"))
        XCTAssertEqual(try family(of: claude).first { $0.id == claude.processIdentifier }?.codingAgent, .claudeCLI)
    }

    func testCompactingDoesNotStartATurn() throws {
        let file = root.appendingPathComponent("compact.jsonl")
        let detector = AgentActivityDetector()
        let summary = #"{"type":"user","isCompactSummary":true,"message":{"content":"Summary"}}"#
        try write([#"{"type":"assistant","message":{"stop_reason":"end_turn"}}"#, summary], to: file, quietFor: 1)
        XCTAssertFalse(detector.isWorking(file, codex: false))
        try write([toolUse("a", 5), toolResult("a", 4), summary], to: file, quietFor: 0)
        XCTAssertTrue(detector.isWorking(file, codex: false), "Compacting during a turn ended it.")
    }
}
