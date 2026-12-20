import AppKit
import CryptoKit
import Foundation
import Security

struct AppVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    init?(string: String, allowTwoPart: Bool = false) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
        let core = normalized.split(separator: "+", maxSplits: 1).first.map(String.init) ?? normalized
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        if allowTwoPart, parts.count == 2,
            let major = Int(parts[0]), major >= 0,
            let minor = Int(parts[1]), minor >= 0
        {
            self.major = major
            self.minor = minor
            self.patch = 0
            return
        }
        guard parts.count == 3,
            let major = Int(parts[0]), major >= 0,
            let minor = Int(parts[1]), minor >= 0,
            let patch = Int(parts[2]), patch >= 0
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init(operatingSystemVersion: OperatingSystemVersion) {
        self.major = operatingSystemVersion.majorVersion
        self.minor = operatingSystemVersion.minorVersion
        self.patch = operatingSystemVersion.patchVersion
    }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct UpdateSource: Equatable, Sendable {
    let id: String
    let displayName: String
    let proxyPrefix: String?
    let checkTimeout: TimeInterval
    let downloadTimeout: TimeInterval

    static let defaultSources: [UpdateSource] = [
        UpdateSource(
            id: "gh-proxy", displayName: "国内加速源 1", proxyPrefix: "https://gh-proxy.com/",
            checkTimeout: 5, downloadTimeout: 60),
        UpdateSource(
            id: "ghfast", displayName: "国内加速源 2", proxyPrefix: "https://ghfast.top/",
            checkTimeout: 5, downloadTimeout: 60),
        UpdateSource(
            id: "cdn-gh-proxy", displayName: "国内加速源 3", proxyPrefix: "https://cdn.gh-proxy.com/",
            checkTimeout: 6, downloadTimeout: 60),
        UpdateSource(
            id: "github", displayName: "GitHub 直连", proxyPrefix: nil,
            checkTimeout: 10, downloadTimeout: 90),
    ]

    func resolveURL(for upstream: URL) -> URL {
        guard let proxyPrefix, !proxyPrefix.isEmpty else { return upstream }
        let normalized = proxyPrefix.hasSuffix("/") ? proxyPrefix : proxyPrefix + "/"
        return URL(string: normalized + upstream.absoluteString) ?? upstream
    }

    static func ordered(_ sources: [UpdateSource], preferredID: String?) -> [UpdateSource] {
        guard let preferredID, let index = sources.firstIndex(where: { $0.id == preferredID }), index > 0 else {
            return sources
        }
        var copy = sources
        let preferred = copy.remove(at: index)
        copy.insert(preferred, at: 0)
        return copy
    }
}

struct ReleaseManifest: Codable, Equatable, Sendable {
    struct Archive: Codable, Equatable, Sendable {
        let name: String
        let url: String
        let sha256: String
        let size: Int64
    }

    let version: String
    let build: String
    let tag: String
    let minimumSystemVersion: String
    let archive: Archive
    let releaseURL: String?
    let publishedAt: String?

    static let maxArchiveBytes: Int64 = 500 * 1024 * 1024

    func validated(
        expectedRepo: String = "yuhuotech/mactask",
        currentOSVersion: AppVersion = AppVersion(
            operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersion)
    ) throws -> (AppVersion, URL, String) {
        guard let parsedVersion = AppVersion(string: version) else {
            throw UpdateError.invalidManifest("版本号格式无效：\(version)")
        }
        guard let requiredOS = AppVersion(string: minimumSystemVersion, allowTwoPart: true) else {
            throw UpdateError.invalidManifest("最低系统版本格式无效：\(minimumSystemVersion)")
        }
        guard currentOSVersion >= requiredOS else {
            throw UpdateError.unsupportedSystemVersion(minimumSystemVersion)
        }
        let expectedPathPrefix = "/\(expectedRepo)/releases/download/"
        guard !archive.name.isEmpty,
            !archive.name.contains("/"),
            !archive.name.contains("\\"),
            archive.name.hasSuffix(".zip"),
            let components = URLComponents(string: archive.url),
            components.scheme == "https",
            components.host == "github.com",
            components.user == nil,
            components.password == nil,
            components.port == nil,
            components.query == nil,
            components.fragment == nil,
            let downloadURL = components.url
        else {
            throw UpdateError.invalidManifest("更新包地址不受信任")
        }
        let rawSegments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
        let hasTraversal = rawSegments.contains { segment in
            let decoded = segment.removingPercentEncoding ?? String(segment)
            return decoded == "." || decoded == ".." || decoded.contains("/") || decoded.contains("\\")
        }
        let standardizedPath = downloadURL.standardized.path
        guard !hasTraversal,
            standardizedPath.hasPrefix(expectedPathPrefix),
            downloadURL.lastPathComponent == archive.name
        else {
            throw UpdateError.invalidManifest("更新包地址不受信任")
        }
        let normalizedSHA = archive.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedSHA.count == 64, normalizedSHA.allSatisfy({ $0.isHexDigit }) else {
            throw UpdateError.invalidManifest("更新清单缺少有效的 SHA-256 校验值")
        }
        guard archive.size > 0, archive.size <= Self.maxArchiveBytes else {
            throw UpdateError.invalidManifest("更新包大小异常")
        }
        return (parsedVersion, downloadURL, normalizedSHA)
    }
}

enum UpdateError: LocalizedError, Equatable, Sendable {
    case invalidManifest(String)
    case unsupportedSystemVersion(String)
    case allSourcesFailed(String)
    case checksumMismatch
    case invalidBundle(String)
    case signatureInvalid(String)
    case unsupportedInstallLocation(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let detail): return "更新清单无效（\(detail)）"
        case .unsupportedSystemVersion(let required): return "新版本需要 macOS \(required) 或更高版本"
        case .allSourcesFailed(let detail): return "无法连接更新源（\(detail)）"
        case .checksumMismatch: return "更新包 SHA-256 校验失败，已拒绝安装"
        case .invalidBundle(let detail): return "更新包结构无效（\(detail)）"
        case .signatureInvalid(let detail): return "签名校验未通过（\(detail)）"
        case .unsupportedInstallLocation(let detail): return detail
        case .installFailed(let detail): return "自动更新失败（\(detail)）"
        }
    }
}

protocol UpdateTransport: Sendable {
    func fetchData(from url: URL, timeout: TimeInterval) async throws -> Data
    func downloadFile(
        from url: URL, timeout: TimeInterval, onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}

struct URLSessionUpdateTransport: UpdateTransport {
    static let defaultMaxManifestBytes = 1_048_576

    private let session: URLSession
    private let maxManifestBytes: Int
    private let maxArchiveBytes: Int64

    init(
        session: URLSession = .shared,
        maxManifestBytes: Int = defaultMaxManifestBytes,
        maxArchiveBytes: Int64 = ReleaseManifest.maxArchiveBytes
    ) {
        self.session = session
        self.maxManifestBytes = maxManifestBytes
        self.maxArchiveBytes = maxArchiveBytes
    }

    func fetchData(from url: URL, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("MacTask-Updater", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"])
        }
        if http.expectedContentLength > Int64(maxManifestBytes) {
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in bytes {
            if data.count >= maxManifestBytes {
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return data
    }

    func downloadFile(
        from url: URL, timeout: TimeInterval, onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("MacTask-Updater", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"])
        }
        let expectedLength = http.expectedContentLength
        if expectedLength > maxArchiveBytes {
            throw URLError(.dataLengthExceedsMaximum)
        }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacTask-Download-\(UUID().uuidString).zip")
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        var succeeded = false
        defer {
            try? handle.close()
            if !succeeded { try? FileManager.default.removeItem(at: destination) }
        }

        var received: Int64 = 0
        var lastReported = -1.0
        var chunk = [UInt8]()
        chunk.reserveCapacity(65536)

        for try await byte in bytes {
            received += 1
            if received > maxArchiveBytes {
                throw URLError(.dataLengthExceedsMaximum)
            }
            chunk.append(byte)
            if chunk.count >= 65536 {
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                if expectedLength > 0 {
                    let progress = min(1, Double(received) / Double(expectedLength))
                    if progress - lastReported >= 0.01 {
                        lastReported = progress
                        onProgress(progress)
                    }
                }
            }
        }
        if !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
        }
        onProgress(1.0)
        succeeded = true
        return destination
    }
}

enum UpdateVerifier {
    static let expectedBundleID = "com.yuhuo.mactask"
    static let expectedTeamID = "3BH46GJY6D"
    static let requirementString =
        "anchor apple generic and identifier \"\(expectedBundleID)\" and certificate leaf[subject.OU] = \"\(expectedTeamID)\""

    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 65536), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verifySignedBundle(at appURL: URL, expectedVersion: String) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
            let raw = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            throw UpdateError.invalidBundle("缺少 Info.plist")
        }
        guard (raw["CFBundleIdentifier"] as? String) == expectedBundleID else {
            throw UpdateError.invalidBundle("Bundle ID 不匹配")
        }
        guard (raw["CFBundleShortVersionString"] as? String) == expectedVersion else {
            throw UpdateError.invalidBundle("包内版本号与清单不一致")
        }

        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let code = staticCode else {
            throw UpdateError.signatureInvalid("无法读取代码签名（OSStatus \(createStatus)）")
        }

        var requirement: SecRequirement?
        let reqStatus = SecRequirementCreateWithString(requirementString as CFString, [], &requirement)
        guard reqStatus == errSecSuccess, let req = requirement else {
            throw UpdateError.signatureInvalid("无法构造签名校验规则（OSStatus \(reqStatus)）")
        }

        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        var error: Unmanaged<CFError>?
        let verifyStatus = SecStaticCodeCheckValidityWithErrors(code, flags, req, &error)
        guard verifyStatus == errSecSuccess else {
            let detail = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "OSStatus \(verifyStatus)"
            throw UpdateError.signatureInvalid(detail)
        }
    }
}

enum UpdateInstaller {
    static func validateInstallTarget(_ targetAppURL: URL) throws {
        guard targetAppURL.pathExtension == "app" else {
            throw UpdateError.unsupportedInstallLocation("当前不是从 .app 应用包启动，无法自动替换更新")
        }
        if targetAppURL.path.hasPrefix("/Volumes/") {
            throw UpdateError.unsupportedInstallLocation("请先将 MacTask 移至「应用程序」目录后再使用自动更新")
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw UpdateError.unsupportedInstallLocation("对目录 \(parentDir.path) 缺少写权限，无法自动替换")
        }
    }

    static func extractArchive(_ zipURL: URL, to stagingDir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, stagingDir.path]
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        try process.run()
        // 先排空 stderr 管道再等待子进程退出，避免输出超过 64 KB 缓冲区引发管道死锁。
        try? stderrPipe.fileHandleForWriting.close()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText =
                String(data: stderrData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw UpdateError.invalidBundle("解压更新包失败：\(errText)")
        }
        let appURL = stagingDir.appendingPathComponent("MacTask.app")
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw UpdateError.invalidBundle("更新包内未找到 MacTask.app")
        }
        return appURL
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    static func makeReplaceScript(
        oldPID: Int32, stagedApp: URL, targetApp: URL, stagingRoot: URL, relaunch: Bool = true
    ) -> String {
        let launchLine = relaunch ? "/usr/bin/open -n \"$target\"" : ":"
        return """
            set -eu
            old_pid=\(oldPID)
            staged=\(shellQuote(stagedApp.path))
            target=\(shellQuote(targetApp.path))
            staging_root=\(shellQuote(stagingRoot.path))
            backup="${target}.old.${old_pid}"

            i=0
            while kill -0 "$old_pid" 2>/dev/null && [ "$i" -lt 100 ]; do
                sleep 0.1
                i=$((i + 1))
            done

            /usr/bin/xattr -dr com.apple.quarantine "$staged" 2>/dev/null || true

            rm -rf "$backup"
            if [ -d "$target" ]; then
                mv "$target" "$backup"
            fi

            if ! mv "$staged" "$target" 2>/dev/null; then
                if ! /usr/bin/ditto "$staged" "$target"; then
                    rm -rf "$target"
                    if [ -d "$backup" ]; then
                        mv "$backup" "$target"
                    fi
                    exit 1
                fi
            fi

            rm -rf "$backup" "$staging_root"
            \(launchLine)
            """
    }

    static func launchReplacement(
        oldPID: Int32, stagedApp: URL, targetApp: URL, stagingRoot: URL
    ) throws {
        let script = makeReplaceScript(
            oldPID: oldPID, stagedApp: stagedApp, targetApp: targetApp, stagingRoot: stagingRoot, relaunch: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

@MainActor
@Observable
final class Updater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(ReleaseManifest, sourceName: String)
        case downloading(ReleaseManifest, progress: Double, sourceName: String)
        case verifying(ReleaseManifest)
        case installing(ReleaseManifest)
        case failed(String)

        var hasUpdate: Bool {
            if case .available = self { return true }
            return false
        }

        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .verifying, .installing: return true
            default: return false
            }
        }
    }

    nonisolated static let upstreamManifestURL = URL(
        string: "https://github.com/yuhuotech/mactask/releases/latest/download/latest.json")!

    private(set) var state: State = .idle
    let currentVersion: AppVersion
    private let sources: [UpdateSource]
    private let transport: UpdateTransport
    private let bundleURL: URL
    private let verifyBundle: @Sendable (URL, String) throws -> Void
    private let launchInstaller: @Sendable (Int32, URL, URL, URL) throws -> Void
    private let terminateApp: @MainActor () -> Void
    private var preferredSourceID: String?
    @ObservationIgnored nonisolated(unsafe) private var backgroundTask: Task<Void, Never>?

    deinit {
        backgroundTask?.cancel()
    }

    init(
        currentVersion: AppVersion = Updater.bundleVersion(),
        sources: [UpdateSource] = UpdateSource.defaultSources,
        transport: UpdateTransport = URLSessionUpdateTransport(),
        bundleURL: URL = Bundle.main.bundleURL,
        verifyBundle: @escaping @Sendable (URL, String) throws -> Void = UpdateVerifier.verifySignedBundle,
        launchInstaller: @escaping @Sendable (Int32, URL, URL, URL) throws -> Void = UpdateInstaller
            .launchReplacement,
        terminateApp: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.currentVersion = currentVersion
        self.sources = sources
        self.transport = transport
        self.bundleURL = bundleURL
        self.verifyBundle = verifyBundle
        self.launchInstaller = launchInstaller
        self.terminateApp = terminateApp
    }

    static func bundleVersion(bundle: Bundle = .main) -> AppVersion {
        let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        return AppVersion(string: raw) ?? AppVersion(major: 0, minor: 0, patch: 0)
    }

    func startBackgroundChecks() {
        guard backgroundTask == nil else { return }
        backgroundTask = Task { [weak self] in
            // 启动后静默延迟 8 秒再检查，避免影响冷启动；之后每 24 小时检查一次，休眠期间不强持有 self。
            try? await Task.sleep(for: .seconds(8), tolerance: .seconds(2))
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    await self.checkForUpdates(userInitiated: false)
                }
                try? await Task.sleep(for: .seconds(24 * 60 * 60), tolerance: .seconds(300))
            }
        }
    }

    func checkForUpdates(userInitiated: Bool) async {
        guard !state.isBusy else { return }
        if userInitiated { state = .checking }

        var lastError = "未知错误"
        for source in UpdateSource.ordered(sources, preferredID: preferredSourceID) {
            let url = source.resolveURL(for: Self.upstreamManifestURL)
            do {
                let data = try await transport.fetchData(from: url, timeout: source.checkTimeout)
                let manifest = try JSONDecoder().decode(ReleaseManifest.self, from: data)
                let (remoteVersion, _, _) = try manifest.validated()
                preferredSourceID = source.id
                if remoteVersion > currentVersion {
                    state = .available(manifest, sourceName: source.displayName)
                } else if userInitiated {
                    state = .upToDate(currentVersion.description)
                }
                return
            } catch UpdateError.unsupportedSystemVersion(let required) {
                if userInitiated {
                    state = .failed(UpdateError.unsupportedSystemVersion(required).localizedDescription)
                }
                return
            } catch {
                lastError = "\(source.displayName)：\(error.localizedDescription)"
            }
        }

        if userInitiated {
            state = .failed(UpdateError.allSourcesFailed(lastError).localizedDescription)
        }
    }

    func installAvailableUpdate() async {
        guard case .available(let manifest, _) = state else { return }
        do {
            try UpdateInstaller.validateInstallTarget(bundleURL)
            let (_, upstreamArchiveURL, expectedSHA256) = try manifest.validated()

            let (zipURL, _) = try await downloadVerifiedArchive(
                manifest: manifest, upstreamURL: upstreamArchiveURL, expectedSHA256: expectedSHA256)
            defer { try? FileManager.default.removeItem(at: zipURL) }

            state = .verifying(manifest)
            let stagingRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("MacTask-Update-\(UUID().uuidString)")
            do {
                let stagedApp = try await Task.detached(priority: .userInitiated) { [verifyBundle] in
                    let appURL = try UpdateInstaller.extractArchive(zipURL, to: stagingRoot)
                    try verifyBundle(appURL, manifest.version)
                    return appURL
                }.value

                state = .installing(manifest)
                try launchInstaller(ProcessInfo.processInfo.processIdentifier, stagedApp, bundleURL, stagingRoot)
                terminateApp()
            } catch {
                try? FileManager.default.removeItem(at: stagingRoot)
                throw error
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func downloadVerifiedArchive(
        manifest: ReleaseManifest, upstreamURL: URL, expectedSHA256: String
    ) async throws -> (URL, UpdateSource) {
        var lastError: Error = UpdateError.allSourcesFailed("没有可用的更新源")
        for source in UpdateSource.ordered(sources, preferredID: preferredSourceID) {
            let downloadURL = source.resolveURL(for: upstreamURL)
            state = .downloading(manifest, progress: 0, sourceName: source.displayName)
            do {
                let fileURL = try await transport.downloadFile(from: downloadURL, timeout: source.downloadTimeout)
                {
                    [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self,
                            case .downloading(_, _, let activeSource) = self.state,
                            activeSource == source.displayName
                        else { return }
                        self.state = .downloading(manifest, progress: progress, sourceName: source.displayName)
                    }
                }
                state = .verifying(manifest)
                let actualSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                guard actualSize == manifest.archive.size else {
                    try? FileManager.default.removeItem(at: fileURL)
                    lastError = UpdateError.checksumMismatch
                    continue
                }
                let actualSHA256 = try await Task.detached(priority: .userInitiated) {
                    try UpdateVerifier.sha256Hex(of: fileURL)
                }.value
                guard actualSHA256 == expectedSHA256 else {
                    try? FileManager.default.removeItem(at: fileURL)
                    lastError = UpdateError.checksumMismatch
                    continue
                }
                preferredSourceID = source.id
                return (fileURL, source)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
