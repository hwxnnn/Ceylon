import Foundation
import os

final class HelperServer: NSObject, NSXPCListenerDelegate {
    /// launchd starts the helper on demand, so it doesn't need to stay resident between sessions.
    private static let idleExitDelay: TimeInterval = 30

    private let queue = DispatchQueue(label: "com.hwxnnn.ceylon.helper.lease")
    private let lease = SleepLease(settings: PowerSettings(), journal: FileSleepJournal(), duration: HelperIdentity.leaseDuration)
    private let log = Logger(subsystem: HelperIdentity.service, category: "lease")
    // Captured at launch: the file on disk may be replaced by an app update while this process runs.
    private let identity = CodeSignature.ownIdentity()
    private let clientRequirement = HelperIdentity.requirement(identifier: HelperIdentity.app)
    private var owner: UUID?
    private var clients = Set<UUID>()
    private var idleSince: TimeInterval?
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
            exitIfIdle()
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
        guard let clientRequirement else { return false }
        connection.setCodeSigningRequirement(clientRequirement)
        let id = UUID()
        // Registering on the lease queue serializes this with the idle exit check.
        queue.sync {
            clients.insert(id)
            idleSince = nil
        }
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

    func end(_ id: UUID, reply: @escaping (Bool, String?) -> Void) {
        queue.async {
            guard self.owner == nil || self.owner == id else { reply(false, nil); return }
            let owned = self.owner == id
            do {
                try self.lease.stop()
                self.owner = nil
                reply(owned, nil)
            } catch { reply(false, error.localizedDescription) }
        }
    }

    func codeIdentity(reply: @escaping (String?) -> Void) { reply(identity) }

    func exitForUpdate(_ id: UUID, reply: @escaping (String?) -> Void) {
        queue.async {
            guard self.owner == nil || self.owner == id else {
                reply("Another Ceylon session is using closed-lid mode.")
                return
            }
            self.recover()
            guard !self.lease.hasPendingRestore else {
                reply("Ceylon couldn’t restore the sleep setting before updating.")
                return
            }
            reply(nil)
            self.log.notice("Exiting so launchd starts the updated helper.")
            // Give XPC time to deliver the reply before exiting.
            self.queue.asyncAfter(deadline: .now() + 0.5) { exit(0) }
        }
    }

    private func disconnect(_ id: UUID) {
        queue.async {
            self.clients.remove(id)
            if self.owner == id { self.recover() }
        }
    }

    private func recover() {
        do { try lease.recover(); owner = nil }
        catch { log.error("Sleep restoration failed: \(error.localizedDescription, privacy: .public)") }
    }

    private func exitIfIdle() {
        guard clients.isEmpty, owner == nil, lease.expiresAt == nil, !lease.hasPendingRestore else {
            idleSince = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard let idleSince else { self.idleSince = now; return }
        if now - idleSince >= Self.idleExitDelay {
            log.info("Exiting while idle.")
            exit(0)
        }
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
    func endLease(reply: @escaping (String?) -> Void) { server.end(id) { _, message in reply(message) } }
    func endLeaseReportingOwnership(reply: @escaping (Bool, String?) -> Void) { server.end(id, reply: reply) }
    func codeIdentity(reply: @escaping (String?) -> Void) { server.codeIdentity(reply: reply) }
    func exitForUpdate(reply: @escaping (String?) -> Void) { server.exitForUpdate(id, reply: reply) }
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
