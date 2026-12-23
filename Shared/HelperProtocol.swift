import Foundation

enum HelperIdentity {
    static let leaseDuration: TimeInterval = 45
    static let app = "com.hwxnnn.ceylon"
    static let helper = "com.hwxnnn.ceylon.helper"
    static let service = "com.hwxnnn.ceylon.helper"
    static let plist = "com.hwxnnn.ceylon.helper.plist"

    /// A code requirement for a peer with the given identifier, signed by this process's Apple team.
    /// Unsigned and ad-hoc builds have no team, so they can't satisfy or create a requirement.
    static func requirement(identifier: String) -> String? {
        guard let team = CodeSignature.ownTeamIdentifier() else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}

@objc(CeylonHelperProtocol) protocol CeylonHelperProtocol {
    /// Replies with an error message, or nil on success.
    func renewLease(reply: @escaping (String?) -> Void)
    /// Keep the original selector for clients still running during an update.
    func endLease(reply: @escaping (String?) -> Void)
    func endLeaseReportingOwnership(reply: @escaping (Bool, String?) -> Void)
    /// Replies with the running helper's code directory hash so the app can detect a stale helper.
    func codeIdentity(reply: @escaping (String?) -> Void)
    /// Restores the sleep setting and exits so launchd starts the helper bundled with the updated app.
    func exitForUpdate(reply: @escaping (String?) -> Void)
}
