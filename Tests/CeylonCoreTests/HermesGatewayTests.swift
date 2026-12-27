import XCTest
@testable import CeylonCore

final class HermesGatewayTests: XCTestCase {
    private var home: URL!
    private var servers: [Server] = []

    override func setUpWithError() throws {
        // A socket's path can't be longer than 103 bytes, and the usual temporary folder uses up most of that.
        home = URL(fileURLWithPath: "/tmp/ceylon-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: home)
    }

    /// Answers questions about active work as Hermes does. Without an answer, it accepts them and says nothing.
    private final class Server {
        private let queue = DispatchQueue(label: "HermesGatewayTests")
        private let source: DispatchSourceRead
        private var answer: String?
        private var unanswered: [Int32] = []

        init(at path: String, answer: String?) throws {
            self.answer = answer
            let listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard result == 0, listen(listener, 8) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
            source.setEventHandler { [unowned self] in reply(on: accept(listener, nil, nil)) }
            source.setCancelHandler { close(listener) }
            source.resume()
        }

        private func reply(on connection: Int32) {
            guard let answer else { unanswered.append(connection); return }
            var buffer = [UInt8](repeating: 0, count: 1_024)
            let count = max(0, read(connection, &buffer, buffer.count))
            guard count > 0 else { close(connection); return }
            let question = try? JSONSerialization.jsonObject(with: Data(buffer.prefix(count))) as? [String: Any]
            let isValid = buffer.contains(10) && question?["verb"] as? String == "active-work" && question?["protocol"] as? Int == 1
            let bytes = Array(((isValid ? answer : #"{"error":"unexpected question"}"#) + "\n").utf8)
            // A long answer arrives in pieces.
            let middle = bytes.count / 2
            _ = bytes[..<middle].withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            usleep(20_000)
            _ = bytes[middle...].withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            close(connection)
        }

        func change(to answer: String?) { queue.sync { self.answer = answer } }

        /// Leaves the socket's file behind, as a crash does.
        func stop() {
            guard !source.isCancelled else { return }
            source.cancel()
            queue.sync { unanswered.forEach { close($0) } }
        }
    }

    private func start(at path: String = "gateway.sock", _ answer: String?) throws -> Server {
        let server = try Server(at: home.appendingPathComponent(path).path, answer: answer)
        servers.append(server)
        return server
    }

    private func work(_ items: String...) -> String {
        #"{"id":1,"protocol":1,"result":{"active_agents":\#(items.count),"active_work":[\#(items.joined(separator: ","))],"pid":1}}"#
    }

    private let turn = #"{"kind":"managed","session":"one","pid":2}"#
    private let waiting = #"{"kind":"managed","session":"two","pid":3,"waiting_for_user":true}"#

    private func isWorking() -> Bool? { HermesGateway(home: home, timeout: 0.2).isWorking() }

    func testSettingsCanFindAnIdleGatewayButIgnoresAStaleSocket() throws {
        let gateway = HermesGateway(home: home)
        XCTAssertFalse(gateway.isRunning)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("profiles/test"), withIntermediateDirectories: true)
        let server = try start(at: "profiles/test/gateway.sock", work())
        XCTAssertTrue(gateway.isRunning)
        XCTAssertEqual(gateway.isWorking(), false)
        server.stop()
        XCTAssertFalse(gateway.isRunning)
    }

    func testStalledProfilesCannotHoldUpAnActiveGatewayOrTheWholeScan() throws {
        let main = try start(work(turn))
        for i in 1...21 {
            try FileManager.default.createDirectory(at: home.appendingPathComponent("profiles/\(i)"), withIntermediateDirectories: true)
            _ = try start(at: "profiles/\(i)/gateway.sock", nil)
        }
        let gateway = HermesGateway(home: home)
        let start = ContinuousClock.now
        XCTAssertEqual(gateway.isWorking(), true)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        main.change(to: work())
        XCTAssertNil(gateway.isWorking())
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(4))
    }

    func testOnlyWorkThatIsNotWaitingForTheUserCounts() throws {
        XCTAssertEqual(isWorking(), false, "Hermes isn't running.")
        let server = try start(work())
        XCTAssertEqual(isWorking(), false)
        server.change(to: work(waiting))
        XCTAssertEqual(isWorking(), false)
        server.change(to: work(waiting, turn))
        XCTAssertEqual(isWorking(), true)
        server.change(to: work(#"{"kind":"cron","job_id":"\#(String(repeating: "x", count: 200_000))"}"#))
        XCTAssertEqual(isWorking(), true)
        server.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("gateway.sock").path))
        XCTAssertEqual(isWorking(), false, "A socket left behind by a crash counted.")
    }

    func testAnUnusableAnswerIsNotTakenAsIdle() throws {
        let server = try start("not JSON")
        XCTAssertNil(isWorking())
        server.change(to: #"{"id":1,"error":{"message":"the gateway loop did not answer"}}"#)
        XCTAssertNil(isWorking())
        server.change(to: nil)
        let start = Date()
        XCTAssertNil(isWorking())
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "A stuck Hermes held up the check.")
    }

    func testFindsTheSocketOfALongHomeFolderAndOfAProfile() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent("elsewhere"), withIntermediateDirectories: true)
        let server = try start(at: "elsewhere/control.sock", work(turn))
        XCTAssertEqual(isWorking(), false)
        let pointer = home.appendingPathComponent("gateway.sock.path")
        try Data((home.path + "/elsewhere/control.sock\n").utf8).write(to: pointer)
        XCTAssertEqual(isWorking(), true)
        server.stop()
        try FileManager.default.removeItem(at: pointer)

        try FileManager.default.createDirectory(at: home.appendingPathComponent("profiles/idle"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("profiles/p"), withIntermediateDirectories: true)
        let main = try start(work()), profile = try start(at: "profiles/p/gateway.sock", work(turn))
        XCTAssertEqual(isWorking(), true, "A profile with a process of its own was missed.")
        profile.change(to: nil)
        XCTAssertNil(isWorking())
        main.change(to: work(turn))
        XCTAssertEqual(isWorking(), true)
    }

    func testAMissedAnswerKeepsTheLastOne() throws {
        let server = try start(work())
        let detector = AgentActivityDetector(hermes: HermesGateway(home: home, timeout: 0.2))
        func active(_ products: Set<AgentProduct> = [.hermes]) -> Set<CodingAgent> {
            detector.activeAgents(processes: [], applications: [], products: products)
        }
        XCTAssertEqual(active(), [])
        server.change(to: nil)
        XCTAssertEqual(active(), [])
        server.change(to: work(turn))
        XCTAssertEqual(active(), [.hermes])
        XCTAssertEqual(active([.codex]), [])
        server.change(to: nil)
        XCTAssertEqual(active(), [.hermes], "A busy moment in Hermes ended its turn.")
        server.change(to: work(waiting))
        XCTAssertEqual(active(), [])
    }
}
