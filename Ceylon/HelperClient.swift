import Foundation
import ServiceManagement

@MainActor
protocol ClosedLidHelper: AnyObject {
    var status: SMAppService.Status { get }
    var onConnectionLoss: (() -> Void)? { get set }
    func register() throws
    func openApprovalSettings()
    func unregister() async throws
    func renew() async throws
    func end() async throws -> Bool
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
    }

    func openApprovalSettings() { SMAppService.openSystemSettingsLoginItems() }

    func unregister() async throws {
        disconnect()
        guard status == .enabled || status == .requiresApproval else { return }
        try await service.unregister()
        Log.helper.notice("Unregistered the helper.")
    }

    private typealias LeaseRequest = (CeylonHelperProtocol, @escaping (Bool, String?) -> Void) -> Void

    func renew() async throws {
        _ = try await perform { proxy, reply in proxy.renewLease { reply($0 == nil, $0) } }
    }

    func end() async throws -> Bool {
        try await perform { $0.endLeaseReportingOwnership(reply: $1) }
    }

    func disconnect() {
        connectionID = nil
        connection?.invalidate()
        connection = nil
    }

    private func perform(_ request: @escaping LeaseRequest) async throws -> Bool {
        guard status == .enabled else {
            throw Self.error(1, String(localized: "Allow Ceylon in System Settings → General → Login Items & Extensions, then try again."))
        }
        do {
            return try await performOnce(request)
        } catch where Self.isConnectionFailure(error) {
            // The helper exits when idle; launchd starts it again for the next connection.
            Log.helper.info("Helper connection ended; retrying once.")
            disconnect()
            onConnectionLoss?()
            return try await performOnce(request)
        }
    }

    private func performOnce(_ request: @escaping LeaseRequest) async throws -> Bool {
        let connection = try await verifiedConnection()
        let (owned, message): (Bool, String?) = try await call(connection) { proxy, reply in
            request(proxy) { owned, message in reply((owned, message)) }
        }
        if let message { throw Self.error(4, Self.localized(message)) }
        guard self.connection === connection else { throw CocoaError(.xpcConnectionInterrupted) }
        return owned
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
                throw Self.error(5, Self.localized(message))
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

    private func call<T: Sendable>(_ connection: NSXPCConnection,
                                  _ request: @escaping (CeylonHelperProtocol, @escaping (T) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let completion = RequestCompletion(continuation)
            // Bound the request even if launchd cannot start the helper.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                completion.finish(.failure(Self.error(2, String(localized: "Ceylon didn’t respond. Check that it’s allowed in Login Items & Extensions."))))
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                completion.finish(.failure(error))
            } as? CeylonHelperProtocol
            guard let proxy else {
                completion.finish(.failure(Self.error(3, String(localized: "Ceylon couldn’t connect. Try again."))))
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

    /// The helper runs outside the app bundle and replies in English, so its messages are translated here.
    /// A number, such as an exit status, is looked up as %@.
    nonisolated static func localized(_ message: String) -> String {
        guard let number = message.firstMatch(of: #/\d+/#) else {
            return Bundle.main.localizedString(forKey: message, value: message, table: nil)
        }
        let key = message.replacingCharacters(in: number.range, with: "%@")
        let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
        return format == key ? message : String(format: format, String(number.output))
    }

    private nonisolated static func error(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "Ceylon.Helper", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private final class RequestCompletion<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func finish(_ result: Result<T, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
