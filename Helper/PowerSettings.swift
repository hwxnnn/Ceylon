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
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw failure("macOS rejected the sleep setting (\(process.terminationStatus)).")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func failure(_ message: String) -> Error {
        NSError(domain: HelperIdentity.service, code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

final class FileSleepJournal: SleepJournal {
    private let url = URL(fileURLWithPath: "/var/db/com.ceylon.Ceylon.sleep-lease.plist")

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
