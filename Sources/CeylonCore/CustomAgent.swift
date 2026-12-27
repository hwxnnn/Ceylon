import CryptoKit
import Foundation
import Darwin

/// An agent the user adds. Their script reports whether it's working.
struct CustomAgentRule: Codable, Identifiable, Equatable {
    static let matchPrefix = "agent:custom:"

    var id = UUID()
    var name: String
    var script: String
    var isEnabled = true

    var matchID: String { Self.matchPrefix + id.uuidString }

    /// Trims the name and normalizes line endings. Returns nil if either field is empty.
    static func validated(name: String, script: String) -> (name: String, script: String)? {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let script = validatedScript(script) else { return nil }
        return (name, script)
    }

    static func validatedScript(_ script: String) -> String? {
        guard !script.contains("\0"), !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return script.replacingOccurrences(of: "\r\n", with: "\n")
    }
}

enum CustomAgentResult: Equatable, Sendable {
    case working, idle
    case failed(String)
}

/// Runs a user's script. Like `grep`, exit status 0 means yes (working), 1 means no (idle), and anything else is an error.
enum CustomAgentScript {
    static let interval: TimeInterval = 10
    static let timeout: TimeInterval = 5

    static let template = String(localized: """
    #!/bin/sh
    # Exit 0 while the agent is working, or 1 while it is idle.
    # Ceylon runs this every 10 seconds during Auto Mode.

    # Example: open, with a session file changed in the last minute.
    pgrep -axq my-agent || exit 1
    find ~/.my-agent/sessions -type f -mtime -60s | grep -q .

    """)

    static func run(_ script: String) async -> CustomAgentResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: runBlocking(script)) }
        }
    }

    static func runBlocking(_ script: String, timeout: TimeInterval = timeout,
                            directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("CeylonAgents")) -> CustomAgentResult {
        let file: URL
        do { file = try prepare(script, in: directory) }
        catch { return .failed(String(localized: "The script couldn’t be saved: \(error.localizedDescription)")) }

        var pipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&pipe) == 0 else { return .failed(String(localized: "The script couldn’t start: \(describe(errno))")) }
        defer { close(pipe[0]) }
        _ = fcntl(pipe[0], F_SETFL, O_NONBLOCK)

        var pid: pid_t = 0
        let status = spawn(script.hasPrefix("#!") ? [file.path] : ["/bin/sh", file.path], errorOutput: pipe[1], pid: &pid)
        close(pipe[1])
        guard status == 0 else {
            return .failed(String(localized: "The script couldn’t start: \(describe(status)). Check the first line."))
        }

        var errorOutput = Data()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            drain(pipe[0], into: &errorOutput)
            // WNOWAIT keeps the process ID reserved until its group has been signalled below.
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { break }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                kill(-pid, SIGKILL)
                // A process stuck in the kernel can outlive SIGKILL. Don't wait for it here.
                DispatchQueue.global(qos: .utility).async { var status: Int32 = 0; waitpid(pid, &status, 0) }
                return .failed(String(localized: "The script took longer than \(timeout.formatted()) seconds."))
            }
            usleep(20_000)
        }
        drain(pipe[0], into: &errorOutput)
        // Anything the script left running would otherwise pile up with every check.
        kill(-pid, SIGKILL)
        var result: Int32 = 0
        waitpid(pid, &result, 0)

        let signal = result & 0x7f
        guard signal == 0 else { return .failed(String(localized: "The script was stopped by signal \(signal).")) }
        switch (result >> 8) & 0xff {
        case 0: return .working
        case 1: return .idle
        case let code:
            let message = String(decoding: errorOutput, as: UTF8.self)
                .replacingOccurrences(of: file.path, with: "script")
                .split(whereSeparator: \.isNewline).first.map { ": \($0)" } ?? "."
            return .failed(String(localized: "The script exited with status \(code)\(message)"))
        }
    }

    /// Scripts run from a private temporary file so their `#!` line works. The saved rule stays the only source.
    private static func prepare(_ script: String, in directory: URL) throws -> URL {
        let data = Data(script.utf8)
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(name)
        if (try? Data(contentsOf: file)) == data, FileManager.default.isExecutableFile(atPath: file.path) { return file }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let partial = directory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: partial.path, contents: data, attributes: [.posixPermissions: 0o700]),
              rename(partial.path, file.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return file
    }

    /// Starts the script in its own process group, so a timeout also stops the commands it launched.
    private static func spawn(_ arguments: [String], errorOutput: Int32, pid: inout pid_t) -> Int32 {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, errorOutput, STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&actions, NSHomeDirectory())
        var signals = sigset_t()
        sigemptyset(&signals)
        posix_spawnattr_setsigmask(&attributes, &signals)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv = arguments.map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        return posix_spawn(&pid, arguments[0], &actions, &attributes, &argv, &envp)
    }

    /// The only variables a script gets, so a test from a terminal or an agent matches Auto Mode.
    /// Ceylon's own aren't passed on, because `open` gives an app everything the shell has exported.
    private static var environment: [String: String] {
        let home = NSHomeDirectory()
        var environment = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
            // Includes the folders where agents are usually installed, which apps opened from Finder don't get.
            "PATH": ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        ]
        environment["SHELL"] = loginShell
        // The one exception, for scripts that use SSH. Its path differs in each login session, so a script can't set it itself.
        environment["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        return environment
    }

    private static let loginShell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) }

    /// Empties the pipe so the script never blocks on it, keeping only the start for an error message.
    private static func drain(_ descriptor: Int32, into output: inout Data) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        // Bounded, so a script that never stops writing can't hold off its timeout.
        for _ in 0..<64 {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return }
            output.append(contentsOf: buffer.prefix(min(count, max(0, 4_096 - output.count))))
        }
    }

    private static func describe(_ code: Int32) -> String { String(cString: strerror(code)) }
}
