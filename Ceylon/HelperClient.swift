import Foundation
import ServiceManagement

@MainActor
protocol ClosedLidHelper: AnyObject {
    var status: SMAppService.Status { get }
    var onConnectionLoss: (() -> Void)? { get set }
    func register() throws
    func unregister() async throws
    func renew() async throws
    func end() async throws
    func disconnect()
}

@MainActor
final class HelperClient: ClosedLidHelper {
    var onConnectionLoss: (() -> Void)?
    private var connectionID: UUID?
    private var connection: NSXPCConnection?
    private let service = SMAppService.daemon(plistName: HelperIdentity.plist)

    var status: SMAppService.Status { service.status }

    func register() throws {
        if status == .notRegistered || status == .notFound { try service.register() }
        if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func unregister() async throws {
        disconnect()
        guard status == .enabled || status == .requiresApproval else { return }
        try await service.unregister()
        Log.helper.notice("Unregistered the helper.")
    }

    func renew() async throws { try await perform { $0.renewLease(reply: $1) } }
    func end() async throws { try await perform { $0.endLease(reply: $1) } }

    func disconnect() {
        connectionID = nil
        connection?.invalidate()
        connection = nil
    }

    private func perform(_ request: @escaping (CeylonHelperProtocol, @escaping (String?) -> Void) -> Void) async throws {
        guard status == .enabled else {
            throw Self.error(1, "Allow Ceylon in System Settings → General → Login Items & Extensions, then try again.")
        }
        do {
            try await performOnce(request)
        } catch where Self.isConnectionFailure(error) {
            // The helper exits when idle; launchd starts it again for the next connection.
            Log.helper.info("Helper connection ended; retrying once.")
            disconnect()
            onConnectionLoss?()
            try await performOnce(request)
        }
    }

    private func performOnce(_ request: @escaping (CeylonHelperProtocol, @escaping (String?) -> Void) -> Void) async throws {
        let connection = try await verifiedConnection()
        if let message = try await call(connection, request) { throw Self.error(4, message) }
        guard self.connection === connection else { throw CocoaError(.xpcConnectionInterrupted) }
    }

    /// Connects to the helper, replacing it first if it isn't the one bundled with this copy of the app.
    private func verifiedConnection() async throws -> NSXPCConnection {
        if let connection { return connection }
        var connection = makeConnection()
        defer {
            if self.connection !== connection { connection.invalidate() }
        }
        let bundled = CodeSignature.identity(of: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/HelperTools/CeylonHelper"))
        if let bundled, let running = try await call(connection, { $0.codeIdentity(reply: $1) }), running != bundled {
            Log.helper.notice("Replacing an outdated helper.")
            if let message = try await call(connection, { $0.exitForUpdate(reply: $1) }) {
                connection.invalidate()
                throw Self.error(5, message)
            }
            connection.invalidate()
            try await Task.sleep(for: .seconds(1))
            connection = makeConnection()
        }
        guard connectionID != nil else { throw CocoaError(.xpcConnectionInterrupted) }
        self.connection = connection
        return connection
    }

    private func makeConnection() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: HelperIdentity.service, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: CeylonHelperProtocol.self)
        // Only talk to a helper signed by this app's team.
        if let requirement = HelperIdentity.requirement(identifier: HelperIdentity.helper) {
            connection.setCodeSigningRequirement(requirement)
        }
        let id = UUID()
        connectionID = id
        let lost: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                self.disconnect()
                self.onConnectionLoss?()
            }
        }
        connection.interruptionHandler = lost
        connection.invalidationHandler = lost
        connection.resume()
        return connection
    }

    private func call(_ connection: NSXPCConnection,
                      _ request: @escaping (CeylonHelperProtocol, @escaping (String?) -> Void) -> Void) async throws -> String? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
            let completion = RequestCompletion(continuation)
            // Bound the request even if launchd cannot start the helper.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                completion.finish(.failure(Self.error(2, "Ceylon’s helper didn’t respond. Check its approval in Login Items & Extensions.")))
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                completion.finish(.failure(error))
            } as? CeylonHelperProtocol
            guard let proxy else {
                completion.finish(.failure(Self.error(3, "Ceylon couldn’t connect to its helper.")))
                return
            }
            request(proxy) { completion.finish(.success($0)) }
        }
    }

    private nonisolated static func isConnectionFailure(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain &&
            [CocoaError.Code.xpcConnectionInterrupted.rawValue, CocoaError.Code.xpcConnectionInvalid.rawValue].contains(error.code)
    }

    private nonisolated static func error(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "Ceylon.Helper", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private final class RequestCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Error>?

    init(_ continuation: CheckedContinuation<String?, Error>) { self.continuation = continuation }

    func finish(_ result: Result<String?, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
