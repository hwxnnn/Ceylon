import Foundation

final class PowerSettings: SleepSettings {
    func isSleepDisabled() throws -> Bool {
        let output = try run(["-g"])
        // Read the system-wide SleepDisabled value, not an idle timer or assertion.
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            if fields.first == "SleepDisabled", let value = fields.last, ["0", "1"].contains(value) {
                return value == "1"
            }
        }
        throw failure("macOS didn’t report its sleep setting. Closed-lid mode was not changed.")
    }

    func setSleepDisabled(_ disabled: Bool) throws {
        _ = try run(["-a", "disablesleep", disabled ? "1" : "0"])
        guard try isSleepDisabled() == disabled else {
            throw failure("macOS didn’t apply the sleep setting. Try again.")
        }
    }

    private func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        return try runBounded(process)
    }

    /// The lease watchdog and disconnect handlers also run on this serial queue.
    /// Never wait indefinitely here, even if a child stops draining or closing its pipe.
    func runBounded(_ process: Process, timeout: TimeInterval = 2) throws -> String {
        let output = Pipe()
        let reader = output.fileHandleForReading
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
            throw failure("Couldn’t prepare to read the sleep setting.")
        }
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw failure("macOS timed out applying the sleep setting. Ceylon will retry.")
        }
        guard process.terminationStatus == 0 else {
            throw failure("macOS rejected the sleep setting (\(process.terminationStatus)).")
        }
        // pmset -g produces a short settings listing. Only read after exit, with a size bound.
        let data = try reader.read(upToCount: 65_536) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private func failure(_ message: String) -> Error {
        NSError(domain: HelperIdentity.service, code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

final class FileSleepJournal: SleepJournal {
    private let url = URL(fileURLWithPath: "/var/db/com.hwxnnn.ceylon.sleep-lease.plist")

    func load() throws -> Bool? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try PropertyListDecoder().decode(Record.self, from: data).original
    }

    func save(original: Bool) throws {
        let data = try PropertyListEncoder().encode(Record(original: original))
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private struct Record: Codable { let original: Bool }
}
