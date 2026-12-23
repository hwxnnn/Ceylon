import Foundation

/// Finds the built-in agents installed on this Mac. Configuration folders don't count, as they outlive an uninstall.
struct AgentInstallation {
    let home: URL
    var environment: [String: String] = [:]
    /// Apps don't inherit the shell's PATH, so the usual install locations are checked directly.
    var systemDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/run/current-system/sw/bin"]
    var applicationDirectories = ["/Applications"]
    /// Looks up installed apps by bundle identifier.
    var applicationURLs: (String) -> [URL]

    var installedProducts: Set<AgentProduct> {
        let directories = commandDirectories
        return Set(AgentProduct.allCases.filter { hasApplication($0) || hasCommand($0, in: directories) })
    }

    private func hasApplication(_ product: AgentProduct) -> Bool {
        let identifiers = CodingAgent.allCases.filter { $0.product == product }.flatMap(\.bundleIdentifiers)
        if identifiers.contains(where: { applicationURLs($0).contains { exists($0) && !$0.pathComponents.contains(".Trash") } }) { return true }
        let folders = applicationDirectories.map { URL(fileURLWithPath: $0) } + [home.appendingPathComponent("Applications")]
        return product.applicationNames.contains { name in folders.contains { exists($0.appendingPathComponent(name)) } }
    }

    private func hasCommand(_ product: AgentProduct, in directories: [URL]) -> Bool {
        directories.contains { directory in
            product.commandNames.contains { isExecutableFile(directory.appendingPathComponent($0)) }
        }
    }

    private var commandDirectories: [URL] {
        let personal = [".local/bin", "bin", ".bun/bin", ".cargo/bin", ".deno/bin", ".npm-global/bin", ".npm/bin", ".yarn/bin", "Library/pnpm",
                        ".volta/bin", ".asdf/shims", ".local/share/mise/shims", ".nix-profile/bin", ".opencode/bin", ".claude/local"]
        // These Node version managers keep a separate command folder for each version.
        let versioned = [(".nvm/versions/node", "bin"), (".local/share/fnm/node-versions", "installation/bin"),
                         ("Library/Application Support/fnm/node-versions", "installation/bin")]
            .flatMap { root, suffix in
                let root = home.appendingPathComponent(root)
                return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
                    .map { root.appendingPathComponent($0).appendingPathComponent(suffix) }
            }
        let path = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        return (systemDirectories + path).map { URL(fileURLWithPath: $0) } + personal.map(home.appendingPathComponent) + versioned
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func isExecutableFile(_ url: URL) -> Bool {
        // Follows links, so one left behind by an uninstall doesn't count.
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue &&
            FileManager.default.isExecutableFile(atPath: url.path)
    }
}
