import Foundation
import Security

enum CodeSignature {
    static func ownTeamIdentifier() -> String? {
        guard let information = ownInformation(),
              let team = information[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return team
    }

    /// The code directory hash of this process's executable.
    static func ownIdentity() -> String? { ownInformation().flatMap(uniqueHash) }

    /// The code directory hash of the executable at a path, for the slice this Mac would run.
    static func identity(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        return information(code).flatMap(uniqueHash)
    }

    private static func ownInformation() -> [String: Any]? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return information(staticCode)
    }

    private static func information(_ code: SecStaticCode) -> [String: Any]? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return information as? [String: Any]
    }

    private static func uniqueHash(_ information: [String: Any]) -> String? {
        (information[kSecCodeInfoUnique as String] as? Data).map { $0.map { String(format: "%02x", $0) }.joined() }
    }
}
