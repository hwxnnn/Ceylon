import Foundation
import ServiceManagement

@MainActor
final class HelperClient {
    private var connection: NSXPCConnection?
    private let service = SMAppService.daemon(plistName: HelperIdentity.plist)

    var status: SMAppService.Status { service.status }

    func register() throws {
        if status == .notRegistered || status == .notFound { try service.register() }
        if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func renew() async throws { try await request(ending: false) }
    func end() async throws { try await request(ending: true) }

    func disconnect() {
        connection?.invalidate()
        connection = nil
    }

    private func request(ending: Bool) async throws {
        guard status == .enabled else {
            throw NSError(domain: "Ceylon.Helper", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Allow Ceylon in System Settings → General → Login Items & Extensions, then try again."
            ])
        }
        if connection == nil {
            let connection = NSXPCConnection(machServiceName: HelperIdentity.service, options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: CeylonHelperProtocol.self)
            connection.resume()
            self.connection = connection
        }
        guard let connection else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let completion = RequestCompletion(continuation)
            // Bound the request even if launchd cannot start the helper.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                completion.finish(NSError(domain: "Ceylon.Helper", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Ceylon’s helper didn’t respond. Check its approval in Login Items & Extensions."
                ]))
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                completion.finish(error)
            } as? CeylonHelperProtocol
            guard let proxy else {
                completion.finish(NSError(domain: "Ceylon.Helper", code: 3))
                return
            }
            let reply: (String?) -> Void = { message in
                completion.finish(message.map {
                    NSError(domain: "Ceylon.Helper", code: 4, userInfo: [NSLocalizedDescriptionKey: $0])
                })
            }
            if ending { proxy.endLease(reply: reply) } else { proxy.renewLease(reply: reply) }
        }
    }
}

private final class RequestCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

    func finish(_ error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        if let error { pending?.resume(throwing: error) } else { pending?.resume() }
    }
}
