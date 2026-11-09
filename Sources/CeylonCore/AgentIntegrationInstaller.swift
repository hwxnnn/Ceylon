import Foundation

/// Installs and removes the local lifecycle adapters for agents without native session records.
/// Ceylon only touches agents whose configuration folder already exists.
struct AgentIntegrationInstaller {
    enum Tool: String, CaseIterable, Identifiable {
        case cursor = "Cursor", opencode = "OpenCode", pi = "Pi"
        var id: String { rawValue }
    }

    static let adapterHeader = "// Ceylon agent activity adapter."

    let home: URL
    let resources: URL
    let executable: URL
    var environment: [String: String] = [:]

    func root(for tool: Tool) -> URL {
        switch tool {
        case .cursor: return home.appendingPathComponent(".cursor")
        case .opencode:
            return URL(fileURLWithPath: environment["OPENCODE_CONFIG_DIR"] ??
                environment["XDG_CONFIG_HOME"].map { $0 + "/opencode" } ?? home.appendingPathComponent(".config/opencode").path)
        case .pi:
            return URL(fileURLWithPath: environment["PI_CODING_AGENT_DIR"] ?? home.appendingPathComponent(".pi/agent").path)
        }
    }

    /// The file Ceylon writes or edits for a tool.
    func file(for tool: Tool) -> URL {
        switch tool {
        case .cursor: return root(for: tool).appendingPathComponent("hooks.json")
        case .opencode: return root(for: tool).appendingPathComponent("plugins/ceylon-activity.js")
        case .pi: return root(for: tool).appendingPathComponent("extensions/ceylon-activity.js")
        }
    }

    /// Agents that appear to be installed, judged by their configuration folder.
    var availableTools: [Tool] {
        Tool.allCases.filter { tool in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root(for: tool).path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    var installedTools: [Tool] {
        Tool.allCases.filter { tool in
            guard let data = try? Data(contentsOf: file(for: tool)) else { return false }
            return tool == .cursor ? CursorHookConfiguration.containsCeylonHook(data) : Self.isCeylonAdapter(data)
        }
    }

    func install() throws {
        for tool in availableTools {
            switch tool {
            case .cursor: try installCursorHooks()
            case .opencode: try installAdapter("opencode.js", to: file(for: tool))
            case .pi: try installAdapter("pi.js", to: file(for: tool))
            }
        }
    }

    /// Removes only Ceylon's files and hook entries, preserving everything else.
    func uninstall() throws {
        for tool in [Tool.opencode, .pi] {
            let url = file(for: tool)
            if let data = try? Data(contentsOf: url), Self.isCeylonAdapter(data) {
                try FileManager.default.removeItem(at: url)
            }
        }
        let cursor = file(for: .cursor)
        if let data = try? Data(contentsOf: cursor), CursorHookConfiguration.containsCeylonHook(data) {
            try write(CursorHookConfiguration.removing(data), to: cursor)
        }
    }

    private func installCursorHooks() throws {
        let cursor = file(for: .cursor)
        let existing = FileManager.default.fileExists(atPath: cursor.path) ? try Data(contentsOf: cursor) : nil
        let command = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'" + CursorHookConfiguration.suffix
        let updated = try CursorHookConfiguration.merging(existing, command: command)
        guard existing != updated else { return }
        if let existing {
            let backup = cursor.appendingPathExtension("ceylon-backup")
            if !FileManager.default.fileExists(atPath: backup.path) { try write(existing, to: backup) }
        }
        try write(updated, to: cursor)
    }

    private func installAdapter(_ name: String, to destination: URL) throws {
        let data = try Data(contentsOf: resources.appendingPathComponent(name))
        if let existing = try? Data(contentsOf: destination) {
            if existing == data { return }
            guard Self.isCeylonAdapter(existing) else {
                throw NSError(domain: "Ceylon.AgentIntegration", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "An existing file at \(destination.path) wasn’t created by Ceylon and was left unchanged."
                ])
            }
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(data, to: destination)
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func isCeylonAdapter(_ data: Data) -> Bool {
        String(data: data, encoding: .utf8)?.hasPrefix(adapterHeader) == true
    }
}
