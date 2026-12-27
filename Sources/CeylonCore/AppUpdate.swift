import Foundation
import Security

/// A version such as "1.2", from a release's tag or an app's Info.plist. Zeros at the end don't matter, so 1.0 is 1.0.0.
struct AppVersion: Comparable, CustomStringConvertible {
    private let parts: [Int]

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard !parts.contains(nil) else { return nil }
        var numbers = parts.compactMap { $0 }
        while numbers.count > 2, numbers.last == 0 { numbers.removeLast() }
        if numbers.count == 1 { numbers.append(0) }
        self.parts = numbers
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (left: AppVersion, right: AppVersion) -> Bool { left.parts.lexicographicallyPrecedes(right.parts) }
}

struct AppRelease: Equatable {
    /// As written on GitHub, where it's part of the download's address.
    let tag: String
    let version: AppVersion
}

enum AppUpdateError: LocalizedError, Equatable {
    case checkFailed, downloadFailed, damaged, needsNewerSystem(version: String, system: String), wrongFolder, installFailed, sheetOpen

    var errorDescription: String? {
        switch self {
        case .checkFailed: String(localized: "Ceylon couldn’t check for updates. Check your network, then try again.")
        case .downloadFailed: String(localized: "The update couldn’t be downloaded. Check your network, then try again.")
        case .damaged: String(localized: "The downloaded update is damaged. Try again later.")
        case .needsNewerSystem(let version, let system): String(localized: "Ceylon \(version) needs macOS \(system) or later.")
        case .wrongFolder: String(localized: "Ceylon can’t update itself from this folder. Move it to Applications, then try again.")
        case .sheetOpen: String(localized: "Finish editing or close the open dialog, then check for updates again.")
        case .installFailed: String(localized: "The update couldn’t be installed. Try again later.")
        }
    }
}

/// Finds, checks, and installs releases from GitHub, in the same way as Website/install.sh.
struct AppUpdateSource {
    var repository = URL(string: "https://github.com/hwxnnn/Ceylon")!
    /// Releases aren't notarized, so the signature is what shows that one is intact and from Ceylon's developer.
    var requirement = #"anchor apple generic and identifier "com.hwxnnn.ceylon" and certificate leaf[subject.OU] = "867PL24QLQ""#
    var session = URLSession(configuration: .ephemeral)

    /// The latest release that isn't a draft or prerelease. GitHub redirects to its page.
    func latestRelease() async throws -> AppRelease {
        var request = URLRequest(url: repository.appendingPathComponent("releases/latest"), timeoutInterval: 20)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await session.data(for: request), Self.succeeded(response),
              let page = response.url, page.deletingLastPathComponent().lastPathComponent == "tag",
              let version = AppVersion(page.lastPathComponent) else { throw AppUpdateError.checkFailed }
        return AppRelease(tag: page.lastPathComponent, version: version)
    }

    /// Downloads a release into a folder and returns the app once it's known to be genuine and to work on this Mac.
    func download(_ release: AppRelease, to folder: URL,
                  system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) async throws -> URL {
        let address = repository.appendingPathComponent("releases/download/\(release.tag)/Ceylon-\(release.tag).zip")
        let archive = folder.appendingPathComponent("Ceylon.zip")
        do {
            let (file, response) = try await session.download(from: address)
            guard Self.succeeded(response) else { throw AppUpdateError.downloadFailed }
            try FileManager.default.moveItem(at: file, to: archive)
        } catch { throw AppUpdateError.downloadFailed }
        let app = folder.appendingPathComponent("Ceylon.app")
        guard Self.unzip(archive, to: folder), isGenuine(app),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              // An older release under a newer name would otherwise undo fixes.
              (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == release.version else { throw AppUpdateError.damaged }
        let current = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        if let minimum = info["LSMinimumSystemVersion"] as? String, let needed = AppVersion(minimum), let current = AppVersion(current), current < needed {
            throw AppUpdateError.needsNewerSystem(version: release.version.description, system: minimum)
        }
        return app
    }

    func isGenuine(_ app: URL) -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }

    /// A folder on the same disk as the app, so the swap at the end can't stop halfway.
    static func temporaryFolder(for app: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    }

    static func canReplace(_ app: URL) -> Bool {
        !app.path.contains("/AppTranslocation/") && FileManager.default.isWritableFile(atPath: app.path) &&
            FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    static func replace(_ app: URL, with update: URL) throws {
        do { _ = try FileManager.default.replaceItemAt(app, withItemAt: update, options: .usingNewMetadataOnly) }
        catch { throw AppUpdateError.installFailed }
    }

    private static func succeeded(_ response: URLResponse) -> Bool { (response as? HTTPURLResponse)?.statusCode == 200 }

    private static func unzip(_ archive: URL, to folder: URL) -> Bool {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, folder.path]
        ditto.standardError = FileHandle.nullDevice
        guard (try? ditto.run()) != nil else { return false }
        ditto.waitUntilExit()
        return ditto.terminationStatus == 0
    }
}

/// Move to Applications never writes over an unrelated, newer or running app.
enum AppMoveError: LocalizedError, Equatable {
    case invalidCopy, occupied, newer, running

    var errorDescription: String? {
        switch self {
        case .invalidCopy: String(localized: "Ceylon couldn’t verify the copied app. The original was left in place.")
        case .occupied: String(localized: "Another item already has that name in Applications. It was left in place.")
        case .newer: String(localized: "Applications already contains a newer version of Ceylon. Open that copy instead.")
        case .running: String(localized: "Quit the copy of Ceylon in Applications before trying again.")
        }
    }
}

extension AppUpdateSource {
    /// Prepare a complete copy on the destination volume before touching the existing installation.
    func installCopy(of source: URL, at destination: URL, isRunning: (URL) -> Bool,
                     prepare: (URL) throws -> Void = { _ in }) throws {
        let manager = FileManager.default
        let staging = try Self.temporaryFolder(for: destination.deletingLastPathComponent())
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("Ceylon.app")
        try manager.copyItem(at: source, to: staged)
        guard let incoming = verifiedVersion(of: staged) else { throw AppMoveError.invalidCopy }
        try prepare(staged)

        let exists = manager.fileExists(atPath: destination.path)
        if exists {
            guard let current = verifiedVersion(of: destination) else { throw AppMoveError.occupied }
            guard current.version < incoming.version ||
                    (current.version == incoming.version && current.build <= incoming.build) else { throw AppMoveError.newer }
            guard !isRunning(destination) else { throw AppMoveError.running }
        }
        // An atomic swap leaves the old bundle in staging. An exclusive rename refuses a newly appeared item.
        let flags = exists ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(staged.path, destination.path, UInt32(flags)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func verifiedVersion(of app: URL) -> (version: AppVersion, build: AppVersion)? {
        guard (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              isGenuine(app),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
              let build = AppVersion(info["CFBundleVersion"] as? String ?? "0") else { return nil }
        return (version, build)
    }
}
