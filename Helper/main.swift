import Foundation
import Security
import os

final class HelperServer: NSObject, NSXPCListenerDelegate {
    private let queue = DispatchQueue(label: "com.ceylon.Ceylon.helper.lease")
    private let lease = SleepLease(settings: PowerSettings(), journal: FileSleepJournal())
    private let log = Logger(subsystem: HelperIdentity.service, category: "lease")
    private var owner: UUID?
    private var watchdog: DispatchSourceTimer?
    private var termination: DispatchSourceSignal?

    override init() {
        super.init()
        queue.sync { recover() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            do {
                try lease.expire(now: Self.leaseTime)
                if lease.expiresAt == nil { owner = nil; recover() }
            } catch { log.error("Sleep restoration failed: \(error.localizedDescription, privacy: .public)") }
        }
        timer.resume()
        watchdog = timer

        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        termination.setEventHandler { [weak self] in
            self?.recover()
            exit(0)
        }
        termination.resume()
        self.termination = termination
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Fail closed for unsigned/ad-hoc helper builds. Authenticate each XPC message
        // against the helper's own team, not just a mutable path or a process ID.
        guard let team = signingTeam() else { return false }
        connection.setCodeSigningRequirement(
            "anchor apple generic and identifier \"\(HelperIdentity.app)\" and certificate leaf[subject.OU] = \"\(team)\""
        )
        let id = UUID()
        connection.exportedInterface = NSXPCInterface(with: CeylonHelperProtocol.self)
        connection.exportedObject = ClientSession(server: self, id: id)
        connection.invalidationHandler = { [weak self] in self?.disconnect(id) }
        connection.interruptionHandler = { [weak self] in self?.disconnect(id) }
        connection.resume()
        return true
    }

    func renew(_ id: UUID, reply: @escaping (String?) -> Void) {
        queue.async {
            guard self.owner == nil || self.owner == id else {
                reply("Another Ceylon session is using closed-lid mode.")
                return
            }
            do {
                try self.lease.renew(now: Self.leaseTime)
                self.owner = id
                reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }

    func end(_ id: UUID, reply: @escaping (String?) -> Void) {
        queue.async {
            guard self.owner == nil || self.owner == id else { reply(nil); return }
            do {
                try self.lease.stop()
                self.owner = nil
                reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }

    private func disconnect(_ id: UUID) {
        queue.async {
            if self.owner == id { self.recover() }
        }
    }

    private func recover() {
        do { try lease.recover(); owner = nil }
        catch { log.error("Sleep restoration failed: \(error.localizedDescription, privacy: .public)") }
    }

    private func signingTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
              team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return team
    }

    // A wall-clock adjustment must not extend a disconnected client's lease.
    private static var leaseTime: Date {
        Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime)
    }
}

final class ClientSession: NSObject, CeylonHelperProtocol {
    private let server: HelperServer
    private let id: UUID

    init(server: HelperServer, id: UUID) { self.server = server; self.id = id }
    func renewLease(reply: @escaping (String?) -> Void) { server.renew(id, reply: reply) }
    func endLease(reply: @escaping (String?) -> Void) { server.end(id, reply: reply) }
}

guard getuid() == 0 else {
    fputs("CeylonHelper must be launched by its approved LaunchDaemon.\n", stderr)
    exit(1)
}
let server = HelperServer()
let listener = NSXPCListener(machServiceName: HelperIdentity.service)
listener.delegate = server
listener.resume()
RunLoop.current.run()
