import Darwin
import Foundation

/// Hermes Agent runs every turn in one background process, including those from a terminal, a messaging app, or a schedule.
/// It answers questions on a socket that only this user can open, so it needs no plugin.
struct HermesGateway {
    var home = ProcessInfo.processInfo.environment["HERMES_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes")
    var timeout: TimeInterval = 0.5

    /// Settings can find a gateway outside PATH without asking what it's doing.
    var isRunning: Bool {
        homes.contains { home in
            guard let path = socketPath(in: home), let connection = connect(to: path, timeout: timeout) else { return false }
            close(connection)
            return true
        }
    }

    /// Whether it's doing anything that isn't waiting for the user. Nil means it's running but didn't give a usable answer.
    func isWorking() -> Bool? {
        let paths = homes.compactMap(socketPath(in:))
        // Share one polling interval across separate gateways so stalled profiles can't block other agents.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var uncertain = false
        for (index, path) in paths.enumerated() {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }
            let allowance = min(timeout, remaining / Double(paths.count - index))
            switch isWorking(at: path, timeout: allowance) {
            case true: return true
            case nil: uncertain = true
            case false: break
            }
        }
        return uncertain ? nil : false
    }

    /// One process usually serves every profile, but a profile can also have its own.
    private var homes: [URL] {
        let profiles = home.appendingPathComponent("profiles")
        return [home] + ((try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? [])
    }

    private func isWorking(at path: String, timeout: TimeInterval) -> Bool? {
        guard let connection = connect(to: path, timeout: timeout) else { return false }
        defer { close(connection) }
        guard let answer = ask(#"{"verb":"active-work","id":1,"protocol":1}"#, on: connection, timeout: timeout),
              let reply = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              let work = (reply["result"] as? [String: Any])?["active_work"] as? [[String: Any]] else { return nil }
        return work.contains { $0["waiting_for_user"] as? Bool != true }
    }

    /// A home folder with a long path keeps its socket elsewhere and points to it.
    private func socketPath(in home: URL) -> String? {
        let path = home.appendingPathComponent("gateway.sock").path
        if FileManager.default.fileExists(atPath: path) { return path }
        guard let pointer = try? Data(contentsOf: home.appendingPathComponent("gateway.sock.path")), pointer.count <= 4_096 else { return nil }
        let target = String(decoding: pointer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return target.hasPrefix("/") && target.hasSuffix("/control.sock") ? target : nil
    }

    /// Fails at once when nothing is listening, as after a crash.
    private func connect(to path: String, timeout: TimeInterval) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        guard connection >= 0 else { return nil }
        let micros = max(1, Int(timeout * 1_000_000)) // Zero would disable socket timeouts.
        var limit = timeval(tv_sec: micros / 1_000_000, tv_usec: Int32(micros % 1_000_000))
        var isOn: Int32 = 1
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(connection, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout.size(ofValue: limit))) }
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &isOn, socklen_t(MemoryLayout.size(ofValue: isOn)))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(connection); return nil }
        return connection
    }

    /// Sends one line and reads the one line that comes back.
    private func ask(_ question: String, on connection: Int32, timeout: TimeInterval) -> Data? {
        let request = Array((question + "\n").utf8)
        guard send(connection, request, request.count, 0) == request.count else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while Date() < deadline, answer.count <= 1_048_576 {
            let count = recv(connection, &buffer, buffer.count, 0)
            guard count > 0 else { return nil }
            answer.append(contentsOf: buffer.prefix(count))
            if buffer[count - 1] == 10 { return answer }
        }
        return nil
    }
}
