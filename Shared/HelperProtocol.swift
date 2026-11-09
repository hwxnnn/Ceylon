import Foundation

enum HelperIdentity {
    static let app = "com.ceylon.Ceylon"
    static let service = "com.ceylon.Ceylon.helper"
    static let plist = "com.ceylon.Ceylon.helper.plist"
}

@objc(CeylonHelperProtocol) protocol CeylonHelperProtocol {
    func renewLease(reply: @escaping (String?) -> Void)
    func endLease(reply: @escaping (String?) -> Void)
}
