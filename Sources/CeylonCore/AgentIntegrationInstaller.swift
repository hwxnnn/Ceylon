import Foundation

/// Installs and removes the local lifecycle adapters for agents without native session records.
/// Ceylon only touches agents whose configuration folder already exists.
struct AgentIntegrationInstaller {
    enum Tool: String, CaseIterable, Identifiable {
        case cursor = "Cursor", opencode = "OpenCode", pi = "Pi", antigravity = "Antigravity"
        var id: String { rawValue }
        var product: AgentProduct {
            switch self {
            case .cursor: .cursor
            case .opencode: .openCode
            case .pi: .pi
            case .antigravity: .antigravity
            }
        }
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
        case .antigravity:
            // The global customization root, shared by the desktop app and the `agy` CLI.
            return home.appendingPathComponent(".gemini/config")
        }
    }

    /// The file Ceylon writes or edits for a tool.
    func file(for tool: Tool) -> URL {
        switch tool {
        case .cursor: return root(for: tool).appendingPathComponent("hooks.json")
        case .opencode: return root(for: tool).appendingPathComponent("plugins/ceylon-activity.js")
        case .pi: return root(for: tool).appendingPathComponent("extensions/ceylon-activity.js")
        case .antigravity: return root(for: tool).appendingPathComponent("hooks.json")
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
            switch tool {
            case .cursor: return CursorHookConfiguration.containsCeylonHook(data)
            case .antigravity: return AntigravityHookConfiguration.containsCeylonHook(data)
            case .opencode, .pi: return Self.isCeylonAdapter(data)
            }
        }
    }

    func install(for products: Set<AgentProduct> = Set(AgentProduct.allCases)) throws {
        try forEach(availableTools.filter { products.contains($0.product) }) { tool in
            switch tool {
            case .cursor: try installCursorHooks()
            case .opencode: try installAdapter("opencode.js", to: file(for: tool))
            case .pi: try installAdapter("pi.js", to: file(for: tool))
            case .antigravity: try installAntigravityHooks()
            }
        }
    }

    /// One agent's unusable configuration must not stop the others. Every failure is reported afterwards.
    private func forEach(_ tools: [Tool], _ operation: (Tool) throws -> Void) throws {
        var failures: [Error] = []
        for tool in tools {
            do { try operation(tool) } catch { failures.append(error) }
        }
        guard failures.count > 1 else {
            if let failure = failures.first { throw failure }
            return
        }
        throw NSError(domain: "Ceylon.AgentIntegration", code: 4, userInfo: [
            NSLocalizedDescriptionKey: failures.map(\.localizedDescription).joined(separator: "\n")
        ])
    }

    /// Removes only Ceylon's files and hook entries, preserving everything else.
    func uninstall() throws {
        try forEach(Tool.allCases) { tool in
            let url = file(for: tool)
            guard let data = try? Data(contentsOf: url) else { return }
            switch tool {
            case .opencode, .pi:
                if Self.isCeylonAdapter(data) { try FileManager.default.removeItem(at: url) }
            case .cursor:
                if CursorHookConfiguration.containsCeylonHook(data) { try write(CursorHookConfiguration.removing(data), to: url) }
            case .antigravity:
                guard AntigravityHookConfiguration.containsCeylonHook(data) else { return }
                if let remaining = try AntigravityHookConfiguration.removing(data) { try write(remaining, to: url) }
                else if isSymbolicLink(url) { try write(Data("{}\n".utf8), to: url) } // Keep the user's link and its target.
                else { try FileManager.default.removeItem(at: url) }
            }
        }
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private var hookCommandPrefix: String {
        "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func installAntigravityHooks() throws {
        let url = file(for: .antigravity)
        let existing = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        let updated = try AntigravityHookConfiguration.merging(existing, command: hookCommandPrefix + AntigravityHookConfiguration.suffix)
        guard existing != updated else { return }
        if let existing, !AntigravityHookConfiguration.containsCeylonHook(existing) {
            let backup = url.appendingPathExtension("ceylon-backup")
            if !FileManager.default.fileExists(atPath: backup.path) { try write(existing, to: backup) }
        }
        try write(updated, to: url)
    }

    private func installCursorHooks() throws {
        let cursor = file(for: .cursor)
        let existing = FileManager.default.fileExists(atPath: cursor.path) ? try Data(contentsOf: cursor) : nil
        let command = hookCommandPrefix + CursorHookConfiguration.suffix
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
                    NSLocalizedDescriptionKey: String(localized: "An existing file at \(destination.path) wasn’t created by Ceylon and was left unchanged.")
                ])
            }
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(data, to: destination)
    }

    private func write(_ data: Data, to url: URL) throws {
        // An atomic write replaces the item at its path, so write through links (e.g. from a dotfiles folder).
        let destination = url.resolvingSymlinksInPath()
        let permissions = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.posixPermissions] ?? 0o600
        try data.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path)
    }

    private static func isCeylonAdapter(_ data: Data) -> Bool {
        String(data: data, encoding: .utf8)?.hasPrefix(adapterHeader) == true
    }
}
