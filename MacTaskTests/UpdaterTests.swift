import Foundation
import Testing

@testable import MacTask

private final class MockUpdateTransport: UpdateTransport, @unchecked Sendable {
    private let lock = NSLock()
    var fetchHandler: (URL, TimeInterval) throws -> Data
    var downloadHandler: (URL, TimeInterval, @escaping @Sendable (Double) -> Void) throws -> URL
    var fetchedURLs: [URL] = []
    var downloadedURLs: [URL] = []

    init(
        fetchHandler: @escaping (URL, TimeInterval) throws -> Data = { _, _ in throw URLError(.timedOut) },
        downloadHandler: @escaping (URL, TimeInterval, @escaping @Sendable (Double) -> Void) throws -> URL = {
            _, _, _ in throw URLError(.timedOut)
        }
    ) {
        self.fetchHandler = fetchHandler
        self.downloadHandler = downloadHandler
    }

    func fetchData(from url: URL, timeout: TimeInterval) async throws -> Data {
        lock.withLock { fetchedURLs.append(url) }
        return try fetchHandler(url, timeout)
    }

    func downloadFile(
        from url: URL, timeout: TimeInterval, onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        lock.withLock { downloadedURLs.append(url) }
        return try downloadHandler(url, timeout, onProgress)
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: (URLRequest) -> (Int, Data)] = [:]

    static func register(host: String, handler: @escaping (URLRequest) -> (Int, Data)) {
        lock.withLock { handlers[host] = handler }
    }

    static func unregister(host: String) {
        lock.withLock { _ = handlers.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
            let handler = Self.lock.withLock({ Self.handlers[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let (status, body) = handler(request)
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": String(body.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct UpdaterTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "MacTaskTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func createFakeBundle(at appURL: URL, bundleID: String, version: String, marker: String = "v1") throws
    {
        let contents = appURL.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": version,
            "CFBundleExecutable": "MacTask",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try Data(marker.utf8).write(to: macOS.appendingPathComponent("MacTask"))
    }

    private func createZip(of appURL: URL, to zipURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--keepParent", appURL.path, zipURL.path]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
    }

    @Test func appVersionParsesAndComparesSemver() {
        #expect(AppVersion(string: "0.2.0") == AppVersion(major: 0, minor: 2, patch: 0))
        #expect(AppVersion(string: "v0.2.1+build.4") == AppVersion(major: 0, minor: 2, patch: 1))
        #expect(AppVersion(string: "0.2.1")! > AppVersion(string: "0.2.0")!)
        #expect(AppVersion(string: "0.10.0")! > AppVersion(string: "0.2.9")!)
        #expect(AppVersion(string: "1.0.0")! > AppVersion(string: "0.9.9")!)
        #expect(AppVersion(string: "0.2") == nil)
        #expect(AppVersion(string: "abc") == nil)
        #expect(AppVersion(string: "-1.0.0") == nil)
        #expect(AppVersion(major: 1, minor: 2, patch: 3).description == "1.2.3")
    }

    @Test func updateSourceResolvesProxyAndReordersPreferred() {
        let upstream = Updater.upstreamManifestURL
        let proxy = UpdateSource(
            id: "p1", displayName: "代理 1", proxyPrefix: "https://gh-proxy.com", checkTimeout: 5,
            downloadTimeout: 30)
        #expect(
            proxy.resolveURL(for: upstream).absoluteString
                == "https://gh-proxy.com/https://github.com/yuhuotech/mactask/releases/latest/download/latest.json"
        )

        let direct = UpdateSource(
            id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 10, downloadTimeout: 60)
        #expect(direct.resolveURL(for: upstream) == upstream)

        let ordered = UpdateSource.ordered(UpdateSource.defaultSources, preferredID: "ghfast")
        #expect(ordered.first?.id == "ghfast")
        #expect(ordered.last?.id == "github")
        #expect(UpdateSource.ordered(UpdateSource.defaultSources, preferredID: nil).first?.id == "gh-proxy")
    }

    @Test func manifestValidationRejectsUntrustedOrMalformedPayloads() throws {
        let goodSHA = String(repeating: "a", count: 64)
        let valid = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.1.zip",
                url: "https://github.com/yuhuotech/mactask/releases/download/v0.2.1/MacTask-universal-0.2.1.zip",
                sha256: goodSHA.uppercased(), size: 1024),
            releaseURL: nil, publishedAt: nil)
        let parsed = try valid.validated()
        #expect(parsed.0 == AppVersion(major: 0, minor: 2, patch: 1))
        #expect(parsed.2 == goodSHA)

        let badVersion = ReleaseManifest(
            version: "bad", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: valid.archive, releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try badVersion.validated() }

        let evilURL = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask.zip", url: "https://evil.example.com/MacTask.zip", sha256: goodSHA, size: 1024),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try evilURL.validated() }

        let badSHA = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.1.zip", url: valid.archive.url, sha256: "not-hex", size: 1024),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try badSHA.validated() }

        let hugeSize = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.1.zip", url: valid.archive.url, sha256: goodSHA,
                size: ReleaseManifest.maxArchiveBytes + 1),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try hugeSize.validated() }

        let traversalPath =
            "https://github.com/yuhuotech/mactask/releases/download/../../../../evil/repo/releases/download/v0.2.1/evil.zip"
        let traversalURL = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "evil.zip",
                url: traversalPath,
                sha256: goodSHA, size: 1024),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try traversalURL.validated() }

        let encodedTraversalURL = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "evil.zip",
                url: "https://github.com/yuhuotech/mactask/releases/download/%2e%2e/%2e%2e/evil/evil.zip",
                sha256: goodSHA, size: 1024),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try encodedTraversalURL.validated() }

        let badMinOS = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "invalid",
            archive: valid.archive, releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try badMinOS.validated() }

        let queryURL = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.1.zip",
                url: valid.archive.url + "?foo=bar",
                sha256: goodSHA, size: 1024),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try queryURL.validated() }

        let filenameMismatch = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "Different.zip",
                url: valid.archive.url,
                sha256: goodSHA, size: 1024),
            releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try filenameMismatch.validated() }

        let futureOS = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "99.0",
            archive: valid.archive, releaseURL: nil, publishedAt: nil)
        #expect(throws: UpdateError.self) { try futureOS.validated() }
    }

    @Test func verifierComputesSHA256AndRejectsUnsignedBundles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("hello.bin")
        try Data("hello mactask".utf8).write(to: file)
        let digest = try UpdateVerifier.sha256Hex(of: file)
        #expect(digest == "15f0682f494984de28b12c427cc97a56be2a16179105342a7d90fe9f6d34cd26")

        // Missing plist fails
        let emptyApp = dir.appendingPathComponent("Empty.app")
        try FileManager.default.createDirectory(at: emptyApp, withIntermediateDirectories: true)
        #expect(throws: UpdateError.self) {
            try UpdateVerifier.verifySignedBundle(at: emptyApp, expectedVersion: "0.2.1")
        }

        // Wrong bundle ID fails
        let wrongID = dir.appendingPathComponent("WrongID.app")
        try createFakeBundle(at: wrongID, bundleID: "com.evil.fake", version: "0.2.1")
        #expect(throws: UpdateError.self) {
            try UpdateVerifier.verifySignedBundle(at: wrongID, expectedVersion: "0.2.1")
        }

        // Wrong version fails
        let wrongVer = dir.appendingPathComponent("WrongVer.app")
        try createFakeBundle(at: wrongVer, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.0")
        #expect(throws: UpdateError.self) {
            try UpdateVerifier.verifySignedBundle(at: wrongVer, expectedVersion: "0.2.1")
        }

        // Unsigned / tampered bundle with matching plist MUST be rejected by Apple Team ID signature check!
        let unsignedApp = dir.appendingPathComponent("Unsigned.app")
        try createFakeBundle(at: unsignedApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.1")
        do {
            try UpdateVerifier.verifySignedBundle(at: unsignedApp, expectedVersion: "0.2.1")
            Issue.record("Expected signatureInvalid error for unsigned bundle")
        } catch let error as UpdateError {
            if case .signatureInvalid = error {
                // Expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // If a real notarized /Applications/MacTask.app exists locally, verify our Security.framework requirement passes it.
        let installedApp = URL(fileURLWithPath: "/Applications/MacTask.app")
        let installedPlist = installedApp.appendingPathComponent("Contents/Info.plist")
        if let plistData = try? Data(contentsOf: installedPlist),
            let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil)
                as? [String: Any],
            let installedVersion = plist["CFBundleShortVersionString"] as? String
        {
            try UpdateVerifier.verifySignedBundle(at: installedApp, expectedVersion: installedVersion)
        }
    }

    @Test func installerValidatesTargetsExtractsAndAtomicallyReplacesApp() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: UpdateError.self) {
            try UpdateInstaller.validateInstallTarget(dir.appendingPathComponent("NotAnApp"))
        }
        #expect(throws: UpdateError.self) {
            try UpdateInstaller.validateInstallTarget(URL(fileURLWithPath: "/Volumes/MacTask 0.2.0/MacTask.app"))
        }

        let targetApp = dir.appendingPathComponent("MacTask.app")
        try createFakeBundle(
            at: targetApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.0", marker: "old")
        try UpdateInstaller.validateInstallTarget(targetApp)

        // Stage a new bundle inside a zip and extract it.
        let srcDir = dir.appendingPathComponent("src")
        let newSrcApp = srcDir.appendingPathComponent("MacTask.app")
        try createFakeBundle(
            at: newSrcApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.1", marker: "new")
        let zipURL = dir.appendingPathComponent("update.zip")
        try createZip(of: newSrcApp, to: zipURL)

        let stagingRoot = dir.appendingPathComponent("staging")
        let extractedApp = try UpdateInstaller.extractArchive(zipURL, to: stagingRoot)
        #expect(FileManager.default.fileExists(atPath: extractedApp.path))

        // Run replacement script with a short-lived dummy PID (relaunch: false) and verify atomic swap + cleanup.
        let dummy = Process()
        dummy.executableURL = URL(fileURLWithPath: "/bin/sleep")
        dummy.arguments = ["0.2"]
        try dummy.run()
        let script = UpdateInstaller.makeReplaceScript(
            oldPID: dummy.processIdentifier, stagedApp: extractedApp, targetApp: targetApp,
            stagingRoot: stagingRoot, relaunch: false)
        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/bin/sh")
        runner.arguments = ["-c", script]
        try runner.run()
        dummy.waitUntilExit()
        runner.waitUntilExit()
        #expect(runner.terminationStatus == 0)

        let installedMarker = try String(
            contentsOf: targetApp.appendingPathComponent("Contents/MacOS/MacTask"), encoding: .utf8)
        #expect(installedMarker == "new")
        #expect(!FileManager.default.fileExists(atPath: stagingRoot.path))
    }

    @MainActor @Test func updaterFallsBackFromProxyToDirectAndHandlesChecksumFallback() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetApp = dir.appendingPathComponent("MacTask.app")
        try createFakeBundle(
            at: targetApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.0", marker: "old")

        let goodSrcApp = dir.appendingPathComponent("good/MacTask.app")
        try createFakeBundle(
            at: goodSrcApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.1", marker: "new")
        let goodZip = dir.appendingPathComponent("good.zip")
        try createZip(of: goodSrcApp, to: goodZip)
        let goodSHA = try UpdateVerifier.sha256Hex(of: goodZip)
        let goodSize = Int64(try Data(contentsOf: goodZip).count)

        let manifest = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.1.zip",
                url: "https://github.com/yuhuotech/mactask/releases/download/v0.2.1/MacTask-universal-0.2.1.zip",
                sha256: goodSHA, size: goodSize),
            releaseURL: nil, publishedAt: nil)
        let manifestData = try JSONEncoder().encode(manifest)

        let sources = [
            UpdateSource(
                id: "cn1", displayName: "国内源 1", proxyPrefix: "https://cn1.example/", checkTimeout: 2,
                downloadTimeout: 5),
            UpdateSource(
                id: "cn2", displayName: "国内源 2", proxyPrefix: "https://cn2.example/", checkTimeout: 2,
                downloadTimeout: 5),
            UpdateSource(
                id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 2, downloadTimeout: 5),
        ]

        // cn1 fails manifest check, cn2 succeeds; during download cn2 returns tampered zip -> falls back to direct!
        let transport = MockUpdateTransport(
            fetchHandler: { url, _ in
                if url.absoluteString.hasPrefix("https://cn1.example/") {
                    throw URLError(.timedOut)
                }
                return manifestData
            },
            downloadHandler: { url, _, onProgress in
                onProgress(0.5)
                let copy = dir.appendingPathComponent("dl-\(UUID().uuidString).zip")
                if url.absoluteString.hasPrefix("https://cn2.example/") {
                    try Data("corrupted-by-proxy".utf8).write(to: copy)
                } else {
                    try FileManager.default.copyItem(at: goodZip, to: copy)
                }
                onProgress(1.0)
                return copy
            }
        )

        final class Box<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: T
            init(_ value: T) { storage = value }
            var value: T {
                get { lock.withLock { storage } }
                set { lock.withLock { storage = newValue } }
            }
        }
        let launchedTarget = Box<URL?>(nil)
        var terminated = false
        let updater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 0),
            sources: sources,
            transport: transport,
            bundleURL: targetApp,
            verifyBundle: { _, expected in #expect(expected == "0.2.1") },
            launchInstaller: { _, _, target, stagingRoot in
                launchedTarget.value = target
                try? FileManager.default.removeItem(at: stagingRoot)
            },
            terminateApp: { terminated = true }
        )

        await updater.checkForUpdates(userInitiated: true)
        #expect(updater.state == .available(manifest, sourceName: "国内源 2"))
        #expect(updater.state.hasUpdate)
        #expect(transport.fetchedURLs.count == 2)

        await updater.installAvailableUpdate()
        #expect(updater.state == .installing(manifest))
        #expect(launchedTarget.value == targetApp)
        #expect(terminated)
        // Download first tried preferred cn2 (bad checksum), then cn1 (good zip in mock) or direct.
        #expect(transport.downloadedURLs.first?.absoluteString.hasPrefix("https://cn2.example/") == true)
        #expect(transport.downloadedURLs.count == 2)
    }

    @MainActor @Test func updaterHandlesUpToDateAndFailureModes() async throws {
        let manifest = ReleaseManifest(
            version: "0.2.0", build: "1", tag: "v0.2.0", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.0.zip",
                url: "https://github.com/yuhuotech/mactask/releases/download/v0.2.0/MacTask-universal-0.2.0.zip",
                sha256: String(repeating: "b", count: 64), size: 100),
            releaseURL: nil, publishedAt: nil)
        let manifestData = try JSONEncoder().encode(manifest)
        let okTransport = MockUpdateTransport(fetchHandler: { _, _ in manifestData })
        let upToDateUpdater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 0),
            sources: [
                UpdateSource(
                    id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 2, downloadTimeout: 5)
            ],
            transport: okTransport)

        await upToDateUpdater.checkForUpdates(userInitiated: false)
        #expect(upToDateUpdater.state == .idle)
        await upToDateUpdater.checkForUpdates(userInitiated: true)
        #expect(upToDateUpdater.state == .upToDate("0.2.0"))

        let failTransport = MockUpdateTransport()
        let failUpdater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 0),
            sources: [
                UpdateSource(
                    id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 2, downloadTimeout: 5)
            ],
            transport: failTransport)
        await failUpdater.checkForUpdates(userInitiated: false)
        #expect(failUpdater.state == .idle)
        await failUpdater.checkForUpdates(userInitiated: true)
        if case .failed(let message) = failUpdater.state {
            #expect(message.contains("无法连接更新源"))
        } else {
            Issue.record("Expected failed state, got \(failUpdater.state)")
        }

        // Manifest requiring a newer macOS version must not be offered and must stop without trying fallback mirrors.
        let futureManifest = ReleaseManifest(
            version: "9.9.9", build: "99", tag: "v9.9.9", minimumSystemVersion: "99.0",
            archive: .init(
                name: "MacTask-universal-9.9.9.zip",
                url: "https://github.com/yuhuotech/mactask/releases/download/v9.9.9/MacTask-universal-9.9.9.zip",
                sha256: String(repeating: "c", count: 64), size: 100),
            releaseURL: nil, publishedAt: nil)
        let futureData = try JSONEncoder().encode(futureManifest)
        let futureTransport = MockUpdateTransport(fetchHandler: { _, _ in futureData })
        let futureUpdater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 0),
            sources: [
                UpdateSource(
                    id: "m1", displayName: "源 1", proxyPrefix: "https://m1.example/", checkTimeout: 2,
                    downloadTimeout: 5),
                UpdateSource(
                    id: "m2", displayName: "源 2", proxyPrefix: nil, checkTimeout: 2, downloadTimeout: 5),
            ],
            transport: futureTransport)
        await futureUpdater.checkForUpdates(userInitiated: false)
        #expect(futureUpdater.state == .idle)
        #expect(futureTransport.fetchedURLs.count == 1)
        await futureUpdater.checkForUpdates(userInitiated: true)
        if case .failed(let message) = futureUpdater.state {
            #expect(message.contains("macOS 99.0"))
        } else {
            Issue.record("Expected failed OS requirement state, got \(futureUpdater.state)")
        }
        #expect(futureTransport.fetchedURLs.count == 2)
    }

    @Test func urlSessionTransportStreamsChunksAndRejectsNon2xx() async throws {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        let bigPayload = Data(repeating: 0x5A, count: 140_000)
        StubURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/ok.json": return (200, Data("{\"ok\":true}".utf8))
            case "/big.zip": return (200, bigPayload)
            default: return (502, Data("bad gateway".utf8))
            }
        }
        defer { StubURLProtocol.unregister(host: host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        let transport = URLSessionUpdateTransport(session: session)

        let okData = try await transport.fetchData(from: URL(string: "https://\(host)/ok.json")!, timeout: 5)
        #expect(String(data: okData, encoding: .utf8) == "{\"ok\":true}")

        await #expect(throws: Error.self) {
            _ = try await transport.fetchData(from: URL(string: "https://\(host)/err")!, timeout: 5)
        }

        final class ProgressTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Double] = []
            func append(_ v: Double) { lock.withLock { values.append(v) } }
            var snapshot: [Double] { lock.withLock { values } }
        }
        let tracker = ProgressTracker()
        let downloaded = try await transport.downloadFile(
            from: URL(string: "https://\(host)/big.zip")!, timeout: 5, onProgress: { tracker.append($0) })
        defer { try? FileManager.default.removeItem(at: downloaded) }
        #expect(try Data(contentsOf: downloaded) == bigPayload)
        #expect(tracker.snapshot.last == 1.0)
        #expect(tracker.snapshot.count >= 2)

        await #expect(throws: Error.self) {
            _ = try await transport.downloadFile(
                from: URL(string: "https://\(host)/err")!, timeout: 5, onProgress: { _ in })
        }

        // Strict size caps reject oversized manifest payloads and oversized archive streams.
        let strictTransport = URLSessionUpdateTransport(
            session: session, maxManifestBytes: 5, maxArchiveBytes: 1_024)
        await #expect(throws: Error.self) {
            _ = try await strictTransport.fetchData(from: URL(string: "https://\(host)/ok.json")!, timeout: 5)
        }
        await #expect(throws: Error.self) {
            _ = try await strictTransport.downloadFile(
                from: URL(string: "https://\(host)/big.zip")!, timeout: 5, onProgress: { _ in })
        }
    }

    @MainActor @Test func updaterRejectsFailedSignatureAndMissingBundleInZip() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Test all UpdateError descriptions and bundleVersion helper.
        let errors: [UpdateError] = [
            .invalidManifest("m"), .unsupportedSystemVersion("15.0"), .allSourcesFailed("s"), .checksumMismatch,
            .invalidBundle("b"), .signatureInvalid("sig"), .unsupportedInstallLocation("loc"),
            .installFailed("inst"),
        ]
        for err in errors { #expect(err.errorDescription?.isEmpty == false) }
        #expect(Updater.bundleVersion(bundle: .main).major >= 0)

        // Zip without MacTask.app inside must fail extractArchive.
        let emptySrc = dir.appendingPathComponent("OtherFolder")
        try FileManager.default.createDirectory(at: emptySrc, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: emptySrc.appendingPathComponent("a.txt"))
        let noAppZip = dir.appendingPathComponent("noapp.zip")
        try createZip(of: emptySrc, to: noAppZip)
        #expect(throws: UpdateError.self) {
            _ = try UpdateInstaller.extractArchive(noAppZip, to: dir.appendingPathComponent("out-noapp"))
        }

        // Corrupt zip fails ditto extraction.
        let corruptZip = dir.appendingPathComponent("corrupt.zip")
        try Data("not-a-zip".utf8).write(to: corruptZip)
        #expect(throws: UpdateError.self) {
            _ = try UpdateInstaller.extractArchive(corruptZip, to: dir.appendingPathComponent("out-corrupt"))
        }

        // End-to-end updater failure when verifyBundle rejects signature: must NOT launch installer or terminate.
        let targetApp = dir.appendingPathComponent("MacTask.app")
        try createFakeBundle(at: targetApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.0")
        let srcApp = dir.appendingPathComponent("src/MacTask.app")
        try createFakeBundle(at: srcApp, bundleID: UpdateVerifier.expectedBundleID, version: "0.2.1")
        let validZip = dir.appendingPathComponent("valid.zip")
        try createZip(of: srcApp, to: validZip)
        let sha = try UpdateVerifier.sha256Hex(of: validZip)
        let size = Int64(try Data(contentsOf: validZip).count)

        let manifest = ReleaseManifest(
            version: "0.2.1", build: "2", tag: "v0.2.1", minimumSystemVersion: "14.0",
            archive: .init(
                name: "MacTask-universal-0.2.1.zip",
                url: "https://github.com/yuhuotech/mactask/releases/download/v0.2.1/MacTask-universal-0.2.1.zip",
                sha256: sha, size: size),
            releaseURL: nil, publishedAt: nil)
        let manifestData = try JSONEncoder().encode(manifest)
        let transport = MockUpdateTransport(
            fetchHandler: { _, _ in manifestData },
            downloadHandler: { _, _, _ in
                let copy = dir.appendingPathComponent("dl-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: validZip, to: copy)
                return copy
            }
        )
        var terminated = false
        let updater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 0),
            sources: [
                UpdateSource(
                    id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 2, downloadTimeout: 5)
            ],
            transport: transport,
            bundleURL: targetApp,
            verifyBundle: { _, _ in throw UpdateError.signatureInvalid("invalid cert") },
            launchInstaller: { _, _, _, _ in Issue.record("Should never launch installer on bad signature") },
            terminateApp: { terminated = true }
        )

        await updater.checkForUpdates(userInitiated: true)
        await updater.installAvailableUpdate()
        #expect(!terminated)
        if case .failed(let message) = updater.state {
            #expect(message.contains("签名校验未通过"))
        } else {
            Issue.record("Expected failed state, got \(updater.state)")
        }
    }
}
