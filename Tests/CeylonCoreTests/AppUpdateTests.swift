import XCTest
@testable import CeylonCore

final class AppUpdateTests: XCTestCase {
    /// Stands in for GitHub. Each path has a status, the page it leads to, and its contents.
    private final class GitHub: URLProtocol {
        nonisolated(unsafe) static var pages: [String: (status: Int, page: String, body: Data)] = [:]
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, let answer = Self.pages[url.path] else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let response = HTTPURLResponse(url: URL(string: answer.page, relativeTo: url)!.absoluteURL, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: answer.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private var root: URL!
    private var source: AppUpdateSource!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GitHub.self]
        source = AppUpdateSource(requirement: #"identifier "com.hwxnnn.ceylon""#, session: URLSession(configuration: configuration))
        GitHub.pages = [:]
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, tool)
    }

    /// An app signed for this Mac only.
    private func makeApp(_ version: String, in folder: String, identifier: String = "com.hwxnnn.ceylon", system: String = "14.0") throws -> URL {
        let app = root.appendingPathComponent(folder + "/Ceylon.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Ceylon").path)
        let info: NSDictionary = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Ceylon", "CFBundlePackageType": "APPL",
                                  "CFBundleShortVersionString": version, "LSMinimumSystemVersion": system]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        try run("/usr/bin/codesign", "--force", "--sign", "-", app.path)
        return app
    }

    private func publish(_ app: URL, as tag: String) throws {
        let archive = root.appendingPathComponent(UUID().uuidString + ".zip")
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", app.path, archive.path)
        let path = "/hwxnnn/Ceylon/releases/download/\(tag)/Ceylon-\(tag).zip"
        GitHub.pages[path] = (200, path, try Data(contentsOf: archive))
    }

    private func download(_ tag: String, system: OperatingSystemVersion = .init(majorVersion: 14, minorVersion: 0, patchVersion: 0)) async throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await source.download(AppRelease(tag: tag, version: AppVersion(tag)!), to: folder, system: system)
    }

    private func assertFails(_ expected: AppUpdateError, line: UInt = #line, _ operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("Expected \(expected)", line: line) }
        catch { XCTAssertEqual(error as? AppUpdateError, expected, line: line) }
    }

    private func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    func testMoveStagesAndChecksTheCopyBeforeReplacingAnything() throws {
        let original = try makeApp("1.0", in: "Applications")
        let incoming = try makeApp("1.1", in: "Downloads")
        let other = try makeApp("9.0", in: "Other", identifier: "test.unrelated")
        let older = try makeApp("0.9", in: "Older")
        let neverRunning: (URL) -> Bool = { _ in false }
        XCTAssertThrowsError(try source.installCopy(of: root.appendingPathComponent("missing"), at: original, isRunning: neverRunning))
        XCTAssertThrowsError(try source.installCopy(of: incoming, at: original, isRunning: neverRunning) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertThrowsError(try source.installCopy(of: incoming, at: original, isRunning: { _ in true })) {
            XCTAssertEqual($0 as? AppMoveError, .running)
        }
        XCTAssertThrowsError(try source.installCopy(of: older, at: original, isRunning: neverRunning)) {
            XCTAssertEqual($0 as? AppMoveError, .newer)
        }
        XCTAssertThrowsError(try source.installCopy(of: incoming, at: other, isRunning: neverRunning)) {
            XCTAssertEqual($0 as? AppMoveError, .occupied)
        }
        XCTAssertThrowsError(try source.installCopy(of: other, at: original, isRunning: neverRunning)) {
            XCTAssertEqual($0 as? AppMoveError, .invalidCopy)
        }
        XCTAssertEqual(version(of: other), "9.0")
        XCTAssertEqual(version(of: original), "1.0")
        XCTAssertTrue(source.isGenuine(original))
        try source.installCopy(of: incoming, at: original, isRunning: neverRunning)
        XCTAssertEqual(version(of: original), "1.1")
        XCTAssertEqual(version(of: incoming), "1.1")
        let fresh = root.appendingPathComponent("Fresh.app")
        try source.installCopy(of: incoming, at: fresh, isRunning: neverRunning)
        XCTAssertEqual(version(of: fresh), "1.1")
    }

    func testVersionsCompareByNumber() {
        let ordered = ["0.9", "1", "1.0.1", "1.1", "1.9.9", "1.10", "2.0"].compactMap(AppVersion.init)
        XCTAssertEqual(ordered.count, 7)
        XCTAssertEqual(ordered, ordered.sorted())
        XCTAssertEqual(AppVersion("1.0.0"), AppVersion("1.0"))
        XCTAssertEqual(AppVersion("1.0.0")?.description, "1.0")
        for invalid in ["", "1.", "v1.0", "1.0-beta", "latest", "1..2", "99999999999999999999"] { XCTAssertNil(AppVersion(invalid), invalid) }
    }

    func testFindsTheLatestRelease() async throws {
        let path = "/hwxnnn/Ceylon/releases/latest"
        await assertFails(.checkFailed) { _ = try await self.source.latestRelease() }
        GitHub.pages[path] = (200, "/hwxnnn/Ceylon/releases/tag/1.1", Data())
        let release = try await source.latestRelease()
        XCTAssertEqual(release, AppRelease(tag: "1.1", version: AppVersion("1.1")!))
        // Without a release, GitHub shows the list of them.
        for (status, page) in [(200, "/hwxnnn/Ceylon/releases"), (200, "/hwxnnn/Ceylon/releases/tag/nightly"), (404, path), (500, path)] {
            GitHub.pages[path] = (status, page, Data())
            await assertFails(.checkFailed) { _ = try await self.source.latestRelease() }
        }
    }

    func testAGenuineReleaseReplacesTheApp() async throws {
        let installed = try makeApp("1.0.0", in: "Applications")
        try publish(makeApp("1.1", in: "new"), as: "1.1")
        let update = try await download("1.1")
        XCTAssertTrue(AppUpdateSource.canReplace(installed))
        let temporary = try AppUpdateSource.temporaryFolder(for: installed)
        try? FileManager.default.removeItem(at: temporary)
        try AppUpdateSource.replace(installed, with: update)
        XCTAssertEqual(version(of: installed), "1.1")
        XCTAssertTrue(source.isGenuine(installed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: update.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path), ["Ceylon.app"])
    }

    func testAnythingElseIsRefused() async throws {
        await assertFails(.downloadFailed) { _ = try await self.download("1.1") }
        let path = "/hwxnnn/Ceylon/releases/download/1.1/Ceylon-1.1.zip"
        GitHub.pages[path] = (404, path, Data())
        await assertFails(.downloadFailed) { _ = try await self.download("1.1") }
        GitHub.pages[path] = (200, path, Data("not a zip".utf8))
        await assertFails(.damaged) { _ = try await self.download("1.1") }

        try publish(makeApp("1.1", in: "other", identifier: "com.example.other"), as: "1.1")
        await assertFails(.damaged) { _ = try await self.download("1.1") }
        try publish(makeApp("1.0", in: "old"), as: "1.1")
        await assertFails(.damaged) { _ = try await self.download("1.1") }

        let changed = try makeApp("1.1", in: "changed")
        let info = changed.appendingPathComponent("Contents/Info.plist")
        try (String(contentsOf: info, encoding: .utf8) + "\n").write(to: info, atomically: true, encoding: .utf8)
        try publish(changed, as: "1.1")
        await assertFails(.damaged) { _ = try await self.download("1.1") }

        // This one is intact, but not signed by Ceylon's developer.
        try publish(makeApp("1.1", in: "unsigned"), as: "1.1")
        _ = try await download("1.1")
        source.requirement = AppUpdateSource().requirement
        await assertFails(.damaged) { _ = try await self.download("1.1") }
    }

    func testAnUpdateForANewerMacOSIsRefused() async throws {
        try publish(makeApp("2.0", in: "new", system: "15.4"), as: "2.0")
        await assertFails(.needsNewerSystem(version: "2.0", system: "15.4")) {
            _ = try await self.download("2.0", system: .init(majorVersion: 15, minorVersion: 3, patchVersion: 2))
        }
        _ = try await download("2.0", system: .init(majorVersion: 15, minorVersion: 4, patchVersion: 0))
    }

    func testAnAppThatCannotBeReplacedStaysAsItWas() async throws {
        let installed = try makeApp("1.0", in: "Applications")
        XCTAssertThrowsError(try AppUpdateSource.replace(installed, with: root.appendingPathComponent("missing.app"))) {
            XCTAssertEqual($0 as? AppUpdateError, .installFailed)
        }
        XCTAssertEqual(version(of: installed), "1.0")
        let folder = installed.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        XCTAssertFalse(AppUpdateSource.canReplace(installed))
        XCTAssertFalse(AppUpdateSource.canReplace(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Ceylon.app")))
    }
}
