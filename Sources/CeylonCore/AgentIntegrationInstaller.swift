import Darwin
import Foundation

/// Installs and removes the local lifecycle adapters for agents that don't report their activity on their own.
/// Ceylon only touches agents whose configuration folder already exists.
struct AgentIntegrationInstaller {
    enum Tool: String, CaseIterable, Identifiable {
        case cursor = "Cursor", opencode = "OpenCode", pi = "Pi", antigravity = "Antigravity", openClaw = "OpenClaw"
        var id: String { rawValue }
        var product: AgentProduct {
            switch self {
            case .cursor: .cursor
            case .opencode: .openCode
            case .pi: .pi
            case .antigravity: .antigravity
            case .openClaw: .openClaw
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
        case .openClaw:
            return environment["OPENCLAW_STATE_DIR"].map { URL(fileURLWithPath: $0) } ?? openClawSettings.deletingLastPathComponent()
        }
    }

    /// OpenClaw also needs an entry here to load the adapter.
    var openClawSettings: URL {
        if let path = environment["OPENCLAW_CONFIG_PATH"] { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: environment["OPENCLAW_STATE_DIR"] ?? home.appendingPathComponent(".openclaw").path)
            .appendingPathComponent("openclaw.json")
    }

    /// The file Ceylon writes or edits for a tool.
    func file(for tool: Tool) -> URL {
        switch tool {
        case .cursor: return root(for: tool).appendingPathComponent("hooks.json")
        case .opencode: return root(for: tool).appendingPathComponent("plugins/ceylon-activity.js")
        case .pi: return root(for: tool).appendingPathComponent("extensions/ceylon-activity.js")
        case .antigravity: return root(for: tool).appendingPathComponent("hooks.json")
        case .openClaw: return root(for: tool).appendingPathComponent("extensions/ceylon-activity/index.js")
        }
    }

    /// Agents that appear to be installed, judged by their configuration folder. OpenClaw's setup hasn't finished without a settings file.
    var availableTools: [Tool] {
        Tool.allCases.filter { tool in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root(for: tool).path, isDirectory: &isDirectory) && isDirectory.boolValue &&
                (tool != .openClaw || FileManager.default.fileExists(atPath: openClawSettings.path))
        }
    }

    var installedTools: [Tool] {
        Tool.allCases.filter { tool in
            guard let data = try? Data(contentsOf: file(for: tool)) else { return false }
            switch tool {
            case .cursor: return CursorHookConfiguration.containsCeylonHook(data)
            case .antigravity: return AntigravityHookConfiguration.containsCeylonHook(data)
            case .opencode, .pi: return Self.isCeylonAdapter(data)
            case .openClaw:
                return Self.isCeylonAdapter(data) && FileManager.default.fileExists(atPath: openClawManifest.path) &&
                    (try? Data(contentsOf: openClawSettings)).map(OpenClawConfiguration.containsCeylonEntry) == true
            }
        }
    }

    /// Whether the user's OpenClaw settings keep the plugin from loading, installed or not. Ceylon never changes that choice.
    var openClawPolicyBlocked: Bool {
        (try? Data(contentsOf: openClawSettings)).map(OpenClawConfiguration.blocksPlugin) == true
    }

    func install(for products: Set<AgentProduct> = Set(AgentProduct.allCases)) throws {
        try forEach(availableTools.filter { products.contains($0.product) }) { tool in
            switch tool {
            case .cursor: try installCursorHooks()
            case .opencode: try installAdapter("opencode.js", to: file(for: tool))
            case .pi: try installAdapter("pi.js", to: file(for: tool))
            case .antigravity: try installAntigravityHooks()
            case .openClaw: try installOpenClawPlugin()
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

    /// Removes only Ceylon's files and hook entries, preserving everything else. Throws if any of them had to stay.
    func uninstall() throws {
        try forEach(Tool.allCases) { try removal(for: $0)?() }
    }

    /// Whether `uninstall()` has anything left to do. That includes files it can't edit until the user repairs them,
    /// so a removal that failed can be tried again, even after Ceylon is reopened.
    var hasPluginRemnants: Bool {
        Tool.allCases.contains { tool in
            do { return try removal(for: tool) != nil } catch { return true }
        }
    }

    /// The step that removes Ceylon from an agent, or nil if there's nothing to remove. Nothing is edited until it's called.
    private func removal(for tool: Tool) throws -> (() throws -> Void)? {
        let url = file(for: tool)
        switch tool {
        case .cursor:
            guard let data = try contents(of: url), CursorHookConfiguration.hasRemnants(data) else { return nil }
            return { try write(CursorHookConfiguration.removing(data), to: url) }
        case .antigravity:
            guard let data = try contents(of: url), AntigravityHookConfiguration.hasRemnants(data) else { return nil }
            return {
                if let remaining = try AntigravityHookConfiguration.removing(data) { try write(remaining, to: url) }
                else if isSymbolicLink(url) { try write(Data("{}\n".utf8), to: url) } // Keep the user's link and its target.
                else { try FileManager.default.removeItem(at: url) }
            }
        case .opencode, .pi:
            guard let data = try contents(of: url), Self.isCeylonAdapter(data) else { return nil }
            return { try FileManager.default.removeItem(at: url) }
        case .openClaw: return try openClawRemoval()
        }
    }

    /// Nil if there's no file. One that can't be read is an error, as it may still have something of Ceylon's.
    private func contents(of url: URL) throws -> Data? {
        FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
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

    private var openClawManifest: URL {
        file(for: .openClaw).deletingLastPathComponent().appendingPathComponent("openclaw.plugin.json")
    }

    private func conflict(at url: URL) -> NSError {
        NSError(domain: "Ceylon.AgentIntegration", code: 2, userInfo: [
            NSLocalizedDescriptionKey: String(localized: "An existing file at \(url.path) wasn’t created by Ceylon and was left unchanged.")
        ])
    }

    /// OpenClaw reloads on a settings change. Validate everything first and publish the entry last.
    private func installOpenClawPlugin() throws {
        let manager = FileManager.default
        let index = file(for: .openClaw)
        let folder = index.deletingLastPathComponent()
        for url in [folder, index, openClawManifest] where isSymbolicLink(url) { throw conflict(at: url) }
        let hadFolder = manager.fileExists(atPath: folder.path)
        let previous = manager.fileExists(atPath: index.path) ? try Data(contentsOf: index) : nil
        if let previous {
            guard Self.isCeylonAdapter(previous) else { throw conflict(at: index) }
        } else if hadFolder, let other = try manager.contentsOfDirectory(atPath: folder.path).first {
            throw conflict(at: folder.appendingPathComponent(other))
        }
        let adapter = try Data(contentsOf: resources.appendingPathComponent("openclaw.js"))
        let manifest = try Data(contentsOf: resources.appendingPathComponent(openClawManifest.lastPathComponent))
        let hadManifest = manager.fileExists(atPath: openClawManifest.path)
        if hadManifest, try Data(contentsOf: openClawManifest) != manifest { throw conflict(at: openClawManifest) }
        let existing = try Data(contentsOf: openClawSettings)
        let updated = try OpenClawConfiguration.enabling(existing)
        let backup = openClawSettings.appendingPathExtension("ceylon-backup")
        var changes: [(url: URL, before: Data?, after: Data)] = []
        func replace(_ url: URL, with data: Data, previous: Data? = nil) throws {
            guard previous != data else { return }
            changes.append((url, previous, data))
            try write(data, to: url)
        }
        do {
            if existing != updated, !manager.fileExists(atPath: backup.path) {
                guard !isSymbolicLink(backup) else { throw conflict(at: backup) }
                try replace(backup, with: existing)
            }
            if !hadFolder { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
            try replace(index, with: adapter, previous: previous)
            if !hadManifest { try replace(openClawManifest, with: manifest) }
            try replace(openClawSettings, with: updated, previous: existing)
        } catch {
            // Undo only our writes. Leave any concurrent edits alone.
            for change in changes.reversed() where (try? Data(contentsOf: change.url)) == change.after {
                if let old = change.before { try? write(old, to: change.url) }
                else { unlink(change.url.path) }
            }
            if !hadFolder { rmdir(folder.path) }
            throw error
        }
    }

    private func openClawRemoval() throws -> (() throws -> Void)? {
        let index = file(for: .openClaw)
        let folder = index.deletingLastPathComponent()
        let manager = FileManager.default
        guard !isSymbolicLink(folder), !isSymbolicLink(index) else {
            // OpenClaw can still load the plugin through a link, but what's behind it is the user's to remove.
            if installedTools.contains(.openClaw) { throw conflict(at: isSymbolicLink(folder) ? folder : index) }
            return nil
        }
        let adapter = try contents(of: index)
        if let adapter, !Self.isCeylonAdapter(adapter) { return nil }
        var ownsManifest = false
        if !isSymbolicLink(openClawManifest), manager.fileExists(atPath: openClawManifest.path) {
            let bundled = try Data(contentsOf: resources.appendingPathComponent(openClawManifest.lastPathComponent))
            ownsManifest = (try? Data(contentsOf: openClawManifest)) == bundled
        }
        let hasFiles = adapter != nil || ownsManifest
        guard hasFiles || !manager.fileExists(atPath: folder.path) else { return nil }
        let settings = try contents(of: openClawSettings).flatMap { OpenClawConfiguration.hasRemnants($0) ? $0 : nil }
        guard hasFiles || settings != nil else { return nil }
        return {
            // Remove the entry first so OpenClaw never reloads a reference to a missing plugin.
            if let settings { try write(OpenClawConfiguration.removing(settings), to: openClawSettings) }
            if ownsManifest { try manager.removeItem(at: openClawManifest) }
            if adapter != nil { try manager.removeItem(at: index) }
            rmdir(folder.path) // Only succeeds if empty, even if another file was just added.
        }
    }

    private func installAdapter(_ name: String, to destination: URL) throws {
        let data = try Data(contentsOf: resources.appendingPathComponent(name))
        if let existing = try? Data(contentsOf: destination) {
            if existing == data { return }
            guard Self.isCeylonAdapter(existing) else { throw conflict(at: destination) }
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
