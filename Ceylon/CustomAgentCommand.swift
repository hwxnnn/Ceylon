import AppKit

/// Lets a coding agent test and add custom agent scripts. The bundled skill explains how to use it.
///
///     Ceylon --test-agent <script-file>
///     Ceylon --add-agent <name> <script-file>
///
/// Both exit like the script itself: 0 for working, 1 for idle, and 2 for an error. A script with an error isn't added.
enum CustomAgentCommand {
    static let requestAdded = Notification.Name("\(HelperIdentity.app).customAgentRequestAdded")

    private static let usage = "Usage: Ceylon --test-agent <script-file>\n       Ceylon --add-agent <name> <script-file>"

    /// Returns nil if the arguments aren't for this command.
    static func run(_ arguments: [String]) -> Int32? {
        switch arguments.dropFirst().first {
        case "--help", "-h":
            print(usage)
            return 0
        case "--test-agent" where arguments.count == 3: return test(file: arguments[2])
        case "--add-agent" where arguments.count == 4: return add(name: arguments[2], file: arguments[3])
        case "--test-agent", "--add-agent":
            return fail(usage)
        default: return nil
        }
    }

    private static func test(file: String) -> Int32 {
        guard let contents = read(file) else { return 2 }
        guard let script = CustomAgentRule.validatedScript(contents) else {
            return fail("The script can't be empty or contain a null byte.")
        }
        return report(runOnce(script))
    }

    private static func add(name: String, file: String) -> Int32 {
        guard let script = read(file) else { return 2 }
        guard let agent = CustomAgentRule.validated(name: name, script: script) else {
            return fail("The name and script can't be empty, and the script can't contain a null byte.")
        }
        let status = report(runOnce(agent.script))
        guard status != 2 else { return fail("Nothing was added.") }

        let saved = UserDefaults.standard.data(forKey: "automation").flatMap {
            try? JSONDecoder().decode(AutomationConfiguration.self, from: $0)
        } ?? AutomationConfiguration()
        let request: URL
        do { request = try CustomAgentInbox().add(.init(name: agent.name, script: agent.script)) }
        catch { return fail("Nothing was added: \(Log.english(error.localizedDescription))") }

        defer {
            let approved = AwakeModel.pluginApproved(defaults: .standard, previouslyInstalled: AwakeModel.bundledAgentInstaller?.installedTools.isEmpty == false)
            if !approved {
                print("Agent detection is off. Install the agent plugin in Ceylon's Settings, under Auto Mode.")
            } else if !saved.agentsEnabled {
                print("Agent detection is off. Turn it on in Ceylon's Settings, under Auto Mode.")
            } else if saved.customAgent(named: agent.name)?.isEnabled == false {
                print("\(agent.name) is unticked in Ceylon's Settings, under Auto Mode.")
            }
        }
        guard isAppRunning else {
            print("Open Ceylon to finish adding \(agent.name).")
            return status
        }
        DistributedNotificationCenter.default().postNotificationName(requestAdded, object: nil, userInfo: nil, deliverImmediately: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while FileManager.default.fileExists(atPath: request.path) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                print("Reopen Ceylon to finish adding \(agent.name).")
                return status
            }
            usleep(50_000)
        }
        print("\(saved.customAgent(named: agent.name) == nil ? "Added" : "Updated") \(agent.name).")
        return status
    }

    /// The app keeps its copies to reuse every few seconds. A single run leaves nothing behind.
    private static func runOnce(_ script: String) -> CustomAgentResult {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CeylonAgentTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        return CustomAgentScript.runBlocking(script, directory: directory)
    }

    private static func report(_ result: CustomAgentResult) -> Int32 {
        switch result {
        case .working: print("Working."); return 0
        case .idle: print("Idle."); return 1
        case .failed(let message): return fail(Log.english(message))
        }
    }

    private static func read(_ file: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)), let script = String(data: data, encoding: .utf8) else {
            _ = fail("Couldn't read \(file).")
            return nil
        }
        guard data.count <= CustomAgentInbox.maximumScriptSize else {
            _ = fail("The script is too large.")
            return nil
        }
        return script
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 2
    }

    private static var isAppRunning: Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
        }
    }
}
