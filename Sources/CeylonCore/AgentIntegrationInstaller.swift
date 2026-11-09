import Foundation

struct AgentIntegrationInstaller {
    let home: URL
    let resources: URL
    let executable: URL
    var environment: [String: String] = [:]

    func install() throws {
        let config = environment["OPENCODE_CONFIG_DIR"] ??
            environment["XDG_CONFIG_HOME"].map { $0 + "/opencode" } ?? home.appendingPathComponent(".config/opencode").path
        let pi = environment["PI_CODING_AGENT_DIR"] ?? home.appendingPathComponent(".pi/agent").path
        try installAdapter("opencode.js", to: URL(fileURLWithPath: config).appendingPathComponent("plugins/ceylon-activity.js"))
        try installAdapter("pi.js", to: URL(fileURLWithPath: pi).appendingPathComponent("extensions/ceylon-activity.js"))

        let cursor = home.appendingPathComponent(".cursor/hooks.json")
        let existing = FileManager.default.fileExists(atPath: cursor.path) ? try Data(contentsOf: cursor) : nil
        let command = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "' --ceylon-cursor-hook"
        let updated = try CursorHookConfiguration.merging(existing, command: command)
        if existing != updated {
            try FileManager.default.createDirectory(at: cursor.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing {
                let backup = cursor.appendingPathExtension("ceylon-backup")
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try existing.write(to: backup, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                }
            }
            try updated.write(to: cursor, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cursor.path)
        }
    }

    private func installAdapter(_ name: String, to destination: URL) throws {
        let data = try Data(contentsOf: resources.appendingPathComponent(name))
        if FileManager.default.fileExists(atPath: destination.path) {
            let existing = try Data(contentsOf: destination)
            if existing == data { return }
            guard String(data: existing, encoding: .utf8)?.hasPrefix("// Ceylon agent activity adapter.") == true else {
                throw NSError(domain: "Ceylon.AgentIntegration", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "An existing file at \(destination.path) wasn’t created by Ceylon and was left unchanged."
                ])
            }
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }
}
