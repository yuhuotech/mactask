import AppKit
import Darwin
import Foundation

enum StorageDeleteMode: Equatable, Sendable {
    case moveToTrash
    case deletePermanently

    var label: String {
        switch self {
        case .moveToTrash: "移入废纸篓"
        case .deletePermanently: "直接彻底删除"
        }
    }
}

enum DeletionEligibility: Equatable, Sendable {
    case allowed
    case blocked(String)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    var reason: String? {
        if case .blocked(let reason) = self { return reason }
        return nil
    }
}

struct DeletedPathMatcher: Sendable {
    private let roots: Set<String>

    init(paths: some Sequence<String>) {
        var set = Set<String>()
        for raw in paths {
            for variant in StorageDeleteGuard.canonicalVariants(of: raw) {
                set.insert(variant.lowercased())
            }
        }
        self.roots = set
    }

    var isEmpty: Bool { roots.isEmpty }

    func matches(_ rawPath: String?) -> Bool {
        guard let rawPath, !roots.isEmpty else { return false }
        for variant in StorageDeleteGuard.canonicalVariants(of: rawPath) {
            let key = variant.lowercased()
            if roots.contains(key) { return true }
            if roots.contains(where: { key.hasPrefix($0 + "/") }) { return true }
        }
        return false
    }
}

enum StorageDeleteGuard {
    // 绝不允许删除的核心系统路径前缀。
    private static let protectedSystemPrefixes: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/private/etc",
        "/dev",
    ]
    private static let protectedSystemPrefixesLower: [String] = protectedSystemPrefixes.map {
        $0.lowercased()
    }

    // 绝不允许删除的系统顶层与关键容器目录本身。
    private static let protectedSystemRoots: Set<String> = [
        "/",
        "/Applications",
        "/Library",
        "/System",
        "/Users",
        "/Volumes",
        "/private",
        "/private/var",
        "/private/tmp",
        "/private/etc",
        "/private/var/folders",
        "/private/var/tmp",
        "/var",
        "/var/folders",
        "/var/tmp",
        "/etc",
        "/tmp",
        "/cores",
        "/dev",
        "/opt",
    ]
    private static let protectedSystemRootsLower: Set<String> = Set(
        protectedSystemRoots.map { $0.lowercased() })

    // 位于 ~/Library/Caches 下受保护的苹果系统同步与基础服务缓存，清理可能破坏 iCloud 或系统索引。
    static let protectedCacheNames: Set<String> = [
        "CloudKit",
        "FamilyCircle",
        "GeoServices",
        "PassKit",
        "com.apple.bird",
        "com.apple.cloudd",
        "com.apple.HomeKit",
        "com.apple.Spotlight",
        "com.apple.helpd",
        "com.apple.nsurlsessiond",
        "com.apple.Safari",
        "com.apple.accountsd",
        "com.apple.iCloudHelper",
    ]
    private static let protectedCacheNamesLower: Set<String> = Set(
        protectedCacheNames.map { $0.lowercased() })

    static func isProtectedCacheName(_ name: String) -> Bool {
        protectedCacheNamesLower.contains(name.lowercased())
    }

    static func canonicalVariants(of rawPath: String) -> [String] {
        let normalized = normalize(rawPath)
        guard !normalized.isEmpty else { return [] }
        let resolved = normalize(URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path)
        if resolved.isEmpty || resolved == normalized {
            return [normalized]
        }
        return [normalized, resolved]
    }

    private static func isAlreadyNormalized(_ path: String) -> Bool {
        guard path.utf8.first == UInt8(ascii: "/") else { return false }
        if path.utf8.count == 1 { return true }
        guard let lastChar = path.last, !lastChar.isWhitespace, lastChar != "/" else { return false }
        var previousSlash = false
        for byte in path.utf8 {
            if previousSlash {
                if byte == UInt8(ascii: "/") || byte == UInt8(ascii: ".") {
                    return false
                }
                previousSlash = false
            } else if byte == UInt8(ascii: "/") {
                previousSlash = true
            }
        }
        return true
    }

    private static func containsAppBundleSegment(_ path: String) -> Bool {
        let utf8 = path.utf8
        var idx = utf8.startIndex
        let end = utf8.endIndex
        while idx < end {
            if utf8[idx] == UInt8(ascii: ".") {
                let i1 = utf8.index(after: idx)
                guard i1 < end else { return false }
                let i2 = utf8.index(after: i1)
                guard i2 < end else { return false }
                let i3 = utf8.index(after: i2)
                guard i3 < end else { return false }
                if (utf8[i1] | 0x20) == UInt8(ascii: "a"),
                    (utf8[i2] | 0x20) == UInt8(ascii: "p"),
                    (utf8[i3] | 0x20) == UInt8(ascii: "p")
                {
                    let i4 = utf8.index(after: i3)
                    if i4 == end || utf8[i4] == UInt8(ascii: "/") {
                        return true
                    }
                }
            }
            idx = utf8.index(after: idx)
        }
        return false
    }

    static func enclosingAppBundlePaths(for path: String) -> [String] {
        let normalized = normalize(path)
        guard !normalized.isEmpty, containsAppBundleSegment(normalized) else { return [] }
        var bundles: [String] = []
        var current = ""
        for component in normalized.split(separator: "/") {
            current += "/\(component)"
            if component.lowercased().hasSuffix(".app") {
                bundles.append(current)
            }
        }
        return bundles
    }

    static func isInsideTrash(path rawPath: String, homePath: String) -> Bool {
        let trashRoots = canonicalVariants(of: homePath).map { ($0 + "/.Trash").lowercased() }
        let candidates = canonicalVariants(of: rawPath).map { $0.lowercased() }
        return candidates.contains { candidate in
            trashRoots.contains { candidate.hasPrefix($0 + "/") }
        }
    }

    static func protectedHomeContainerPaths(homePath: String) -> Set<String> {
        let base = normalize(homePath)
        let suffixes = [
            "",
            "/Applications",
            "/Desktop",
            "/Documents",
            "/Downloads",
            "/Library",
            "/Library/Application Support",
            "/Library/Application Support/CrashReporter",
            "/Library/Caches",
            "/Library/Containers",
            "/Library/Developer",
            "/Library/Developer/CoreSimulator",
            "/Library/Developer/CoreSimulator/Caches",
            "/Library/Developer/Xcode",
            "/Library/Developer/Xcode/Archives",
            "/Library/Developer/Xcode/DerivedData",
            "/Library/Developer/Xcode/iOS DeviceSupport",
            "/Library/Group Containers",
            "/Library/Logs",
            "/Library/Preferences",
            "/Movies",
            "/Music",
            "/Pictures",
            "/.Trash",
        ]
        return Set(suffixes.map { base + $0 })
    }

    static func normalize(_ rawPath: String) -> String {
        if isAlreadyNormalized(rawPath) {
            return rawPath
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    struct ValidationContext: Sendable {
        let homePath: String
        fileprivate let protectedContainersLower: Set<String>
        fileprivate let cachesRootsLower: [String]
        fileprivate let activeAppsLower: Set<String>?
        fileprivate let activeAppPrefixesLower: [String]

        init(
            homePath: String = NSHomeDirectory(),
            runningAppPaths: Set<String>? = nil,
            resolveRunningAppSymlinks: Bool = true
        ) {
            self.homePath = homePath
            let homeVariants = StorageDeleteGuard.canonicalVariants(of: homePath)
            self.protectedContainersLower = Set(
                homeVariants
                    .flatMap { StorageDeleteGuard.protectedHomeContainerPaths(homePath: $0) }
                    .map { $0.lowercased() }
            )
            self.cachesRootsLower = homeVariants.map { ($0 + "/Library/Caches").lowercased() }
            if let runningAppPaths {
                var set = Set<String>(minimumCapacity: runningAppPaths.count)
                if resolveRunningAppSymlinks {
                    for path in runningAppPaths {
                        for variant in StorageDeleteGuard.canonicalVariants(of: path) {
                            set.insert(variant.lowercased())
                        }
                    }
                } else {
                    for path in runningAppPaths {
                        let normalized = StorageDeleteGuard.normalize(path)
                        if !normalized.isEmpty {
                            set.insert(normalized.lowercased())
                        }
                    }
                }
                self.activeAppsLower = set
                self.activeAppPrefixesLower = set.map { $0 + "/" }
            } else {
                self.activeAppsLower = nil
                self.activeAppPrefixesLower = []
            }
        }
    }

    // 纯内存从已采样的进程列表提取运行中 .app 包路径，供 SwiftUI 渲染热路径复用，避免逐行触发 sysctl。
    static func runningAppBundlePaths(from rows: [ProcessRow]) -> Set<String> {
        var result = Set<String>()
        for row in rows {
            guard let exe = row.executablePath, !exe.isEmpty else { continue }
            for bundle in enclosingAppBundlePaths(for: exe) {
                result.insert(bundle)
            }
        }
        return result
    }

    // 纯 Darwin 线程安全读取所有运行中 .app 的顶层包路径，避免后台线程触碰 NSWorkspace/CGS 引发竞态崩溃。
    static func runningAppBundlePaths() -> Set<String> {
        guard let list = try? DarwinSysctl.readProcessList() else { return [] }

        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var result = Set<String>()
        for entry in list {
            let proc = entry.kp_proc
            guard proc.p_stat != SZOMB, proc.p_pid > 1 else { continue }
            let len = proc_pidpath(proc.p_pid, &pathBuf, UInt32(pathBuf.count))
            guard len > 0 else { continue }
            let exe = String(decoding: pathBuf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            for bundle in enclosingAppBundlePaths(for: exe) {
                result.insert(bundle)
            }
        }
        return result
    }

    static func validateDeletion(
        path rawPath: String,
        homePath: String = NSHomeDirectory(),
        runningAppPaths: Set<String>? = nil
    ) -> DeletionEligibility {
        validateDeletion(
            path: rawPath,
            context: ValidationContext(homePath: homePath, runningAppPaths: runningAppPaths)
        )
    }

    static func validateDeletion(
        path rawPath: String,
        context: ValidationContext
    ) -> DeletionEligibility {
        let variants = canonicalVariants(of: rawPath)
        guard !variants.isEmpty else {
            return .blocked("路径为空，无法删除")
        }

        let lowerVariants = variants.map { $0.lowercased() }

        for candidate in lowerVariants {
            if protectedSystemRootsLower.contains(candidate) {
                return .blocked("系统根级目录受保护，不可删除")
            }
            for prefix in protectedSystemPrefixesLower
            where candidate == prefix || candidate.hasPrefix(prefix + "/") {
                return .blocked("macOS 系统保护路径，不可删除")
            }
            if context.protectedContainersLower.contains(candidate) {
                return .blocked("核心容器目录本身不可删除，仅可清理其中的具体子项")
            }
        }

        // 检查是否为受保护的苹果核心缓存目录（兼容 APFS 大小写不敏感路径）。
        for candidate in lowerVariants {
            for root in context.cachesRootsLower where candidate.hasPrefix(root + "/") {
                let relative = String(candidate.dropFirst(root.count + 1))
                let topName = relative.split(separator: "/").first.map(String.init) ?? ""
                if protectedCacheNamesLower.contains(topName) {
                    return .blocked("该项属于系统核心同步缓存，已自动保护")
                }
            }
        }

        // 若目标为正在运行的 .app 应用包、其内部子路径，或包含运行中应用的目录，阻止删除避免异常。
        let activeAppsLower: Set<String>
        if let precomputed = context.activeAppsLower {
            activeAppsLower = precomputed
        } else {
            let enclosingBundles = variants.flatMap(enclosingAppBundlePaths(for:))
            if enclosingBundles.contains(where: {
                FileManager.default.fileExists(atPath: $0 + "/Contents/Info.plist")
            }) {
                activeAppsLower = Set(
                    runningAppBundlePaths().flatMap(canonicalVariants(of:)).map { $0.lowercased() })
            } else {
                activeAppsLower = []
            }
        }

        if !activeAppsLower.isEmpty {
            let activePrefixes =
                context.activeAppsLower != nil
                ? context.activeAppPrefixesLower
                : activeAppsLower.map { $0 + "/" }
            for candidate in lowerVariants {
                if activeAppsLower.contains(candidate) {
                    return .blocked("应用正在运行中，请先退出后再删除")
                }
                if activePrefixes.contains(where: { candidate.hasPrefix($0) }) {
                    return .blocked("应用正在运行中，请先退出后再删除")
                }
                let candidatePrefix = candidate + "/"
                if activeAppsLower.contains(where: { $0.hasPrefix(candidatePrefix) }) {
                    return .blocked("应用正在运行中，请先退出后再删除")
                }
            }
        }

        return .allowed
    }
}

enum CleanupSafetyLevel: String, Equatable, Sendable {
    case safe = "安全可清"
    case developer = "开发缓存"
    case caution = "按需确认"

    var defaultSelected: Bool {
        switch self {
        case .safe, .developer: true
        case .caution: false
        }
    }
}

struct CleanupItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let size: UInt64
    let modifiedAt: Date?
    let isDirectory: Bool
    let isTrashContent: Bool
    let safety: CleanupSafetyLevel
    let note: String
    var selected: Bool

    var shortPath: String {
        StorageScanEngine.shortDisplayPath(path)
    }
}

struct CleanupCategory: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let symbol: String
    let accentHex: UInt32
    let safety: CleanupSafetyLevel
    let requiresFullDiskAccess: Bool
    let accessDenied: Bool
    var items: [CleanupItem]

    var totalSize: UInt64 {
        items.reduce(UInt64(0)) { $0 &+ $1.size }
    }

    var selectedSize: UInt64 {
        items.reduce(UInt64(0)) { $0 &+ ($1.selected ? $1.size : 0) }
    }

    var selectedCount: Int {
        items.reduce(0) { $0 + ($1.selected ? 1 : 0) }
    }

    var allSelected: Bool {
        !items.isEmpty && items.allSatisfy(\.selected)
    }

    var partiallySelected: Bool {
        let count = selectedCount
        return count > 0 && count < items.count
    }
}

struct SkippedCleanupItem: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let reason: String
}

struct StorageDeleteOutcome: Equatable, Sendable {
    let deletedPaths: [String]
    let freedBytes: UInt64
    let skipped: [SkippedCleanupItem]
    let mode: StorageDeleteMode

    var deletedCount: Int { deletedPaths.count }

    var pillText: String {
        if deletedCount == 0 && !skipped.isEmpty {
            return "清理受阻"
        }
        return "已释放 \(freedBytes.compactDiskSize)"
    }

    var summaryText: String {
        if deletedCount == 0 {
            if let first = skipped.first {
                return "未能清理（\(first.reason)）"
            }
            return "未选择任何可清理项目"
        }
        let actionWord = mode == .moveToTrash ? "已移入废纸篓" : "已彻底清理"
        let base = "\(actionWord) \(deletedCount) 项，释放 \(freedBytes.storageSize)"
        if skipped.isEmpty {
            return base
        }
        return "\(base)（跳过 \(skipped.count) 项）"
    }
}

struct LocalSnapshotSummary: Equatable, Sendable {
    let count: Int
    let names: [String]

    static func parse(_ output: String) -> LocalSnapshotSummary {
        let names =
            output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("com.apple.TimeMachine.") || $0.hasPrefix("com.apple.os.update-") }
        return LocalSnapshotSummary(count: names.count, names: names)
    }

    static func readLive() -> LocalSnapshotSummary? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", "/"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            return parse(text)
        } catch {
            return nil
        }
    }
}

enum StorageCleanupEngine {
    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "ipsw"]
    static let maxItemsPerCategory = 80

    struct NamedCacheTarget: Sendable {
        let name: String
        let relativePath: String
        let safety: CleanupSafetyLevel
        let note: String
    }

    static let xcodeTargets: [NamedCacheTarget] = [
        NamedCacheTarget(
            name: "Xcode DerivedData（构建缓存）",
            relativePath: "Library/Developer/Xcode/DerivedData",
            safety: .developer,
            note: "编译中间产物，清理后重新构建自动生成"
        ),
        NamedCacheTarget(
            name: "Xcode iOS 设备调试符号",
            relativePath: "Library/Developer/Xcode/iOS DeviceSupport",
            safety: .developer,
            note: "真机调试符号缓存，重新连接设备会自动提取"
        ),
        NamedCacheTarget(
            name: "CoreSimulator 模拟器缓存",
            relativePath: "Library/Developer/CoreSimulator/Caches",
            safety: .developer,
            note: "模拟器镜像与运行时缓存，可安全清理"
        ),
        NamedCacheTarget(
            name: "Xcode Archives（发版归档）",
            relativePath: "Library/Developer/Xcode/Archives",
            safety: .caution,
            note: "历史打包归档与 dSYM，默认不勾选，请确认无需保留再清理"
        ),
    ]

    static let packageManagerTargets: [NamedCacheTarget] = [
        NamedCacheTarget(
            name: "Homebrew 下载缓存",
            relativePath: "Library/Caches/Homebrew",
            safety: .developer,
            note: "brew 安装包的下载压缩包缓存，不影响已装软件"
        ),
        NamedCacheTarget(
            name: "npm 下载缓存",
            relativePath: ".npm/_cacache",
            safety: .developer,
            note: "npm 离线包缓存，重新安装时可从源拉取"
        ),
        NamedCacheTarget(
            name: "pnpm 缓存",
            relativePath: "Library/Caches/pnpm",
            safety: .developer,
            note: "pnpm 元数据与下载缓存"
        ),
        NamedCacheTarget(
            name: "Yarn 缓存",
            relativePath: "Library/Caches/Yarn",
            safety: .developer,
            note: "Yarn 全局下载缓存"
        ),
        NamedCacheTarget(
            name: "Bun 安装缓存",
            relativePath: ".bun/install/cache",
            safety: .developer,
            note: "Bun 包下载缓存"
        ),
        NamedCacheTarget(
            name: "pip 缓存 (Library)",
            relativePath: "Library/Caches/pip",
            safety: .developer,
            note: "Python pip wheel 下载缓存"
        ),
        NamedCacheTarget(
            name: "pip 缓存 (~/.cache)",
            relativePath: ".cache/pip",
            safety: .developer,
            note: "Python pip 下载缓存"
        ),
        NamedCacheTarget(
            name: "uv 包缓存",
            relativePath: ".cache/uv",
            safety: .developer,
            note: "uv Python 包与 wheel 缓存"
        ),
        NamedCacheTarget(
            name: "Go 模块下载缓存",
            relativePath: "go/pkg/mod/cache",
            safety: .developer,
            note: "Go 模块压缩包下载缓存，不影响已编译产物"
        ),
        NamedCacheTarget(
            name: "Gradle 构建缓存",
            relativePath: ".gradle/caches",
            safety: .developer,
            note: "Gradle 依赖与任务缓存，下次构建会自动拉取"
        ),
        NamedCacheTarget(
            name: "Cargo 源码包缓存",
            relativePath: ".cargo/registry/cache",
            safety: .developer,
            note: "Rust crate 下载压缩包缓存"
        ),
        NamedCacheTarget(
            name: "HuggingFace 模型缓存",
            relativePath: ".cache/huggingface",
            safety: .caution,
            note: "本地下载的 AI 模型权重（体积可能很大，重新下载耗时，默认不勾选）"
        ),
    ]

    static func scanAll(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        hasFullDiskAccess: Bool = true,
        runningAppPaths: Set<String>? = nil
    ) throws -> [CleanupCategory] {
        let resolvedApps = runningAppPaths ?? StorageDeleteGuard.runningAppBundlePaths()
        let context = StorageDeleteGuard.ValidationContext(
            homePath: home.path, runningAppPaths: resolvedApps)
        var counter = 0
        let trash = try scanTrash(
            home: home, hasFullDiskAccess: hasFullDiskAccess, context: context, counter: &counter)
        let caches = try scanUserCaches(
            home: home, hasFullDiskAccess: hasFullDiskAccess, context: context, counter: &counter)
        let logs = try scanLogs(home: home, context: context, counter: &counter)
        let installers = try scanDownloadInstallers(
            home: home, hasFullDiskAccess: hasFullDiskAccess, context: context, counter: &counter)
        let xcode = try scanNamedTargets(
            id: "xcode",
            name: "Xcode 与模拟器缓存",
            subtitle: "DerivedData、模拟器缓存、设备符号与归档",
            symbol: "hammer.fill",
            accentHex: 0x7357F6,
            safety: .developer,
            home: home,
            targets: xcodeTargets,
            expandChildrenForSelectedTargets: ["DerivedData", "iOS DeviceSupport", "Archives"],
            context: context,
            counter: &counter
        )
        let pkgCaches = try scanNamedTargets(
            id: "pkg-caches",
            name: "开发包管理器缓存",
            subtitle: "Homebrew、npm、pnpm、pip、uv、Go、Gradle 等",
            symbol: "shippingbox.fill",
            accentHex: 0x0E9F8F,
            safety: .developer,
            home: home,
            targets: packageManagerTargets,
            expandChildrenForSelectedTargets: [],
            context: context,
            counter: &counter
        )

        return [trash, caches, logs, installers, xcode, pkgCaches].sorted { lhs, rhs in
            if lhs.accessDenied != rhs.accessDenied { return !lhs.accessDenied }
            if lhs.totalSize != rhs.totalSize { return lhs.totalSize > rhs.totalSize }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func scanTrash(
        home: URL,
        hasFullDiskAccess: Bool,
        context: StorageDeleteGuard.ValidationContext,
        counter: inout Int
    ) throws -> CleanupCategory {
        guard hasFullDiskAccess else {
            return deniedCategory(
                id: "trash", name: "废纸篓", subtitle: "开启完全磁盘访问权限后自动扫描 ~/.Trash",
                symbol: "trash.fill", accentHex: 0xE5484D, safety: .safe)
        }
        let trashURL = home.appendingPathComponent(".Trash")
        let scanned = try scanDirectChildren(
            in: trashURL,
            context: context,
            safety: .safe,
            isTrashContent: true,
            note: "废纸篓内待清空文件",
            filter: { _ in true },
            counter: &counter
        )
        return CleanupCategory(
            id: "trash",
            name: "废纸篓",
            subtitle: "~/.Trash · 清理即永久清空",
            symbol: "trash.fill",
            accentHex: 0xE5484D,
            safety: .safe,
            requiresFullDiskAccess: true,
            accessDenied: scanned.denied,
            items: scanned.items
        )
    }

    private static func scanUserCaches(
        home: URL,
        hasFullDiskAccess: Bool,
        context: StorageDeleteGuard.ValidationContext,
        counter: inout Int
    ) throws -> CleanupCategory {
        guard hasFullDiskAccess else {
            return deniedCategory(
                id: "user-caches", name: "用户应用缓存", subtitle: "开启完全磁盘访问权限后自动扫描 ~/Library/Caches",
                symbol: "archivebox.fill", accentHex: 0xE5900B, safety: .safe)
        }
        let cachesURL = home.appendingPathComponent("Library/Caches")
        // Homebrew / pip / pnpm / Yarn 归入开发包管理器分组，避免两处重复统计。
        let delegatedNamesLower: Set<String> = ["homebrew", "pip", "pnpm", "yarn"]
        let scanned = try scanDirectChildren(
            in: cachesURL,
            context: context,
            safety: .safe,
            isTrashContent: false,
            note: "应用临时缓存，清理后自动重建",
            filter: { url in
                let name = url.lastPathComponent
                return !StorageDeleteGuard.isProtectedCacheName(name)
                    && !delegatedNamesLower.contains(name.lowercased())
            },
            counter: &counter
        )
        return CleanupCategory(
            id: "user-caches",
            name: "用户应用缓存",
            subtitle: "~/Library/Caches（已自动排除苹果核心同步缓存）",
            symbol: "archivebox.fill",
            accentHex: 0xE5900B,
            safety: .safe,
            requiresFullDiskAccess: true,
            accessDenied: scanned.denied,
            items: scanned.items
        )
    }

    private static func scanLogs(
        home: URL,
        context: StorageDeleteGuard.ValidationContext,
        counter: inout Int
    ) throws -> CleanupCategory {
        let roots = [
            (home.appendingPathComponent("Library/Logs"), "应用历史运行日志"),
            (home.appendingPathComponent("Library/Application Support/CrashReporter"), "历史崩溃诊断报告"),
        ]
        var merged: [CleanupItem] = []
        var anyDenied = false
        var anyAccessible = false
        for (root, note) in roots {
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            let scanned = try scanDirectChildren(
                in: root,
                context: context,
                safety: .safe,
                isTrashContent: false,
                note: note,
                filter: { _ in true },
                counter: &counter
            )
            if scanned.denied {
                anyDenied = true
            } else {
                anyAccessible = true
                merged.append(contentsOf: scanned.items)
            }
        }
        merged.sort { $0.size > $1.size }
        if merged.count > maxItemsPerCategory {
            merged = Array(merged.prefix(maxItemsPerCategory))
        }
        return CleanupCategory(
            id: "user-logs",
            name: "应用日志与崩溃报告",
            subtitle: "~/Library/Logs 与崩溃诊断日志",
            symbol: "doc.text.fill",
            accentHex: 0x2574F4,
            safety: .safe,
            requiresFullDiskAccess: false,
            accessDenied: anyDenied && !anyAccessible,
            items: merged
        )
    }

    private static func scanDownloadInstallers(
        home: URL,
        hasFullDiskAccess: Bool,
        context: StorageDeleteGuard.ValidationContext,
        counter: inout Int
    ) throws -> CleanupCategory {
        guard hasFullDiskAccess else {
            return deniedCategory(
                id: "installers", name: "下载目录旧安装包",
                subtitle: "开启完全磁盘访问权限后自动扫描 ~/Downloads 中的 .dmg / .pkg",
                symbol: "arrow.down.circle.fill", accentHex: 0x0284C7, safety: .safe)
        }
        let downloadsURL = home.appendingPathComponent("Downloads")
        let scanned = try scanDirectChildren(
            in: downloadsURL,
            context: context,
            safety: .safe,
            isTrashContent: false,
            note: "软件安装包文件，安装完成后通常无需保留",
            filter: { url in
                installerExtensions.contains(url.pathExtension.lowercased())
            },
            counter: &counter
        )
        return CleanupCategory(
            id: "installers",
            name: "下载目录旧安装包",
            subtitle: "~/Downloads 中的 .dmg / .pkg / .ipsw 安装包",
            symbol: "arrow.down.circle.fill",
            accentHex: 0x0284C7,
            safety: .safe,
            requiresFullDiskAccess: true,
            accessDenied: scanned.denied,
            items: scanned.items
        )
    }

    private static func scanNamedTargets(
        id: String,
        name: String,
        subtitle: String,
        symbol: String,
        accentHex: UInt32,
        safety: CleanupSafetyLevel,
        home: URL,
        targets: [NamedCacheTarget],
        expandChildrenForSelectedTargets: Set<String>,
        context: StorageDeleteGuard.ValidationContext,
        counter: inout Int
    ) throws -> CleanupCategory {
        let fm = FileManager.default
        var items: [CleanupItem] = []

        for target in targets {
            try Task.checkCancellation()
            let url = home.appendingPathComponent(target.relativePath)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

            // 对 DerivedData / Archives 等容器目录展开直接子项，避免触发核心容器目录保护并支持细粒度勾选。
            if isDir.boolValue && expandChildrenForSelectedTargets.contains(url.lastPathComponent) {
                let scanned = try scanDirectChildren(
                    in: url,
                    context: context,
                    safety: target.safety,
                    isTrashContent: false,
                    note: target.note,
                    filter: { _ in true },
                    counter: &counter
                )
                items.append(contentsOf: scanned.items)
                continue
            }

            guard StorageDeleteGuard.validateDeletion(path: url.path, context: context).isAllowed else {
                // 若命中容器保护，降级扫描其直接子项。
                if isDir.boolValue {
                    let scanned = try scanDirectChildren(
                        in: url,
                        context: context,
                        safety: target.safety,
                        isTrashContent: false,
                        note: target.note,
                        filter: { _ in true },
                        counter: &counter
                    )
                    items.append(contentsOf: scanned.items)
                }
                continue
            }

            let size = try measurePath(url, isDir: isDir.boolValue, counter: &counter)
            guard size > 0 else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            items.append(
                CleanupItem(
                    id: url.path,
                    name: target.name,
                    path: url.path,
                    size: size,
                    modifiedAt: values?.contentModificationDate,
                    isDirectory: isDir.boolValue,
                    isTrashContent: false,
                    safety: target.safety,
                    note: target.note,
                    selected: target.safety.defaultSelected
                )
            )
        }

        items.sort { $0.size > $1.size }
        if items.count > maxItemsPerCategory {
            items = Array(items.prefix(maxItemsPerCategory))
        }
        return CleanupCategory(
            id: id,
            name: name,
            subtitle: subtitle,
            symbol: symbol,
            accentHex: accentHex,
            safety: safety,
            requiresFullDiskAccess: false,
            accessDenied: false,
            items: items
        )
    }

    private static func scanDirectChildren(
        in directory: URL,
        context: StorageDeleteGuard.ValidationContext,
        safety: CleanupSafetyLevel,
        isTrashContent: Bool,
        note: String,
        filter: (URL) -> Bool,
        counter: inout Int
    ) throws -> (items: [CleanupItem], denied: Bool) {
        let fm = FileManager.default
        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(StorageScanEngine.resourceKeys),
                options: []
            )
        } catch {
            if StorageScanEngine.isPermissionError(error) {
                return ([], true)
            }
            return ([], false)
        }

        var items: [CleanupItem] = []
        items.reserveCapacity(contents.count)

        for child in contents {
            try Task.checkCancellation()
            guard filter(child) else { continue }
            guard let values = try? child.resourceValues(forKeys: StorageScanEngine.resourceKeys) else { continue }
            if values.isSymbolicLink == true { continue }
            guard StorageDeleteGuard.validateDeletion(path: child.path, context: context).isAllowed else {
                continue
            }
            let isDir = values.isDirectory == true
            let size = try measurePath(child, isDir: isDir, counter: &counter)
            guard size > 0 else { continue }
            items.append(
                CleanupItem(
                    id: child.path,
                    name: child.lastPathComponent,
                    path: child.path,
                    size: size,
                    modifiedAt: values.contentModificationDate,
                    isDirectory: isDir,
                    isTrashContent: isTrashContent,
                    safety: safety,
                    note: note,
                    selected: safety.defaultSelected
                )
            )
        }

        items.sort { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if items.count > maxItemsPerCategory {
            items = Array(items.prefix(maxItemsPerCategory))
        }
        return (items, false)
    }

    private static func measurePath(_ url: URL, isDir: Bool, counter: inout Int) throws -> UInt64 {
        if !isDir {
            let values = try? url.resourceValues(forKeys: StorageScanEngine.resourceKeys)
            return values.map(StorageScanEngine.fileAllocatedSize(from:)) ?? 0
        }
        var dummyLarge: [StorageEntry] = []
        return try StorageScanEngine.measureDirectory(
            url,
            categoryName: "",
            accentHex: 0,
            largeThreshold: .max,
            largeItems: &dummyLarge,
            collectLargeFiles: false,
            visitedCounter: &counter
        )
    }

    private static func deniedCategory(
        id: String, name: String, subtitle: String, symbol: String, accentHex: UInt32, safety: CleanupSafetyLevel
    ) -> CleanupCategory {
        CleanupCategory(
            id: id,
            name: name,
            subtitle: subtitle,
            symbol: symbol,
            accentHex: accentHex,
            safety: safety,
            requiresFullDiskAccess: true,
            accessDenied: true,
            items: []
        )
    }
}

struct StorageCleanupExecutor: Sendable {
    typealias TrashFn = @Sendable (URL) throws -> Void
    typealias RemoveFn = @Sendable (URL) throws -> Void
    typealias RunningAppsProvider = @Sendable () -> Set<String>

    private let homePath: String
    private let trashItem: TrashFn
    private let removeItem: RemoveFn
    private let runningAppsProvider: RunningAppsProvider

    init(
        homePath: String = NSHomeDirectory(),
        trashItem: @escaping TrashFn = { url in
            _ = try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        },
        removeItem: @escaping RemoveFn = { url in
            try FileManager.default.removeItem(at: url)
        },
        runningAppsProvider: @escaping RunningAppsProvider = {
            StorageDeleteGuard.runningAppBundlePaths()
        }
    ) {
        self.homePath = homePath
        self.trashItem = trashItem
        self.removeItem = removeItem
        self.runningAppsProvider = runningAppsProvider
    }

    static let live = StorageCleanupExecutor()

    func execute(
        items: [CleanupItem],
        mode: StorageDeleteMode,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) -> StorageDeleteOutcome {
        var deletedPaths: [String] = []
        var freedBytes: UInt64 = 0
        var skipped: [SkippedCleanupItem] = []
        let runningApps = runningAppsProvider()
        let context = StorageDeleteGuard.ValidationContext(
            homePath: homePath, runningAppPaths: runningApps)
        let total = items.count

        for (index, item) in items.enumerated() {
            onProgress?(index, total, item.name)
            let eligibility = StorageDeleteGuard.validateDeletion(path: item.path, context: context)
            guard eligibility.isAllowed else {
                skipped.append(
                    SkippedCleanupItem(
                        path: item.path, name: item.name, reason: eligibility.reason ?? "路径受保护"))
                continue
            }

            let url = URL(fileURLWithPath: item.path)
            do {
                // 废纸篓内的文件本身已在废纸篓中，必须走彻底移除才能释放空间。
                if mode == .moveToTrash && !item.isTrashContent {
                    try trashItem(url)
                } else {
                    try removeItem(url)
                }
                deletedPaths.append(item.path)
                freedBytes &+= item.size
            } catch {
                skipped.append(
                    SkippedCleanupItem(
                        path: item.path, name: item.name, reason: error.localizedDescription))
            }
        }
        onProgress?(total, total, "")

        return StorageDeleteOutcome(
            deletedPaths: deletedPaths,
            freedBytes: freedBytes,
            skipped: skipped,
            mode: mode
        )
    }

    func deleteSingle(
        path: String,
        name: String,
        size: UInt64,
        mode: StorageDeleteMode
    ) -> StorageDeleteOutcome {
        let isTrashContent = StorageDeleteGuard.isInsideTrash(path: path, homePath: homePath)
        let item = CleanupItem(
            id: path,
            name: name,
            path: path,
            size: size,
            modifiedAt: nil,
            isDirectory: false,
            isTrashContent: isTrashContent,
            safety: .safe,
            note: "",
            selected: true
        )
        return execute(items: [item], mode: mode)
    }
}

@MainActor
@Observable
final class StorageCleaner {
    private(set) var categories: [CleanupCategory] = []
    private(set) var scanning = false
    private(set) var cleaning = false
    private(set) var cleanProgress: Double = 0
    private(set) var cleaningItemName: String?
    private(set) var lastOutcome: StorageDeleteOutcome?
    private(set) var lastScannedAt: Date?
    private(set) var localSnapshots: LocalSnapshotSummary?
    private(set) var hasFullDiskAccess: Bool

    @ObservationIgnored private let home: URL
    @ObservationIgnored private let fullDiskAccessProvider: @Sendable () -> Bool
    @ObservationIgnored private let executor: StorageCleanupExecutor
    @ObservationIgnored private let snapshotReader: @Sendable () -> LocalSnapshotSummary?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var cleanTask: Task<Void, Never>?

    deinit {
        if let activeObserver {
            notificationCenter.removeObserver(activeObserver)
        }
        scanTask?.cancel()
    }

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fullDiskAccessProvider: @escaping @Sendable () -> Bool = { FullDiskAccess.probe() },
        executor: StorageCleanupExecutor = .live,
        snapshotReader: @escaping @Sendable () -> LocalSnapshotSummary? = { LocalSnapshotSummary.readLive() },
        notificationCenter: NotificationCenter = .default,
        observeAppActivation: Bool = true
    ) {
        self.home = home
        self.fullDiskAccessProvider = fullDiskAccessProvider
        self.executor = executor
        self.snapshotReader = snapshotReader
        self.notificationCenter = notificationCenter
        self.hasFullDiskAccess = fullDiskAccessProvider()
        if observeAppActivation {
            activeObserver = notificationCenter.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshAuthorizationIfChanged()
                }
            }
        }
    }

    var totalReclaimableBytes: UInt64 {
        categories.reduce(UInt64(0)) { $0 &+ $1.totalSize }
    }

    var selectedBytes: UInt64 {
        categories.reduce(UInt64(0)) { $0 &+ $1.selectedSize }
    }

    var selectedCount: Int {
        categories.reduce(0) { $0 + $1.selectedCount }
    }

    var selectedItems: [CleanupItem] {
        categories.flatMap { $0.items.filter(\.selected) }
    }

    var selectedAllInTrash: Bool {
        let items = selectedItems
        return !items.isEmpty && items.allSatisfy(\.isTrashContent)
    }

    func ensureScanned() {
        guard !cleaning else { return }
        let granted = fullDiskAccessProvider()
        if granted != hasFullDiskAccess {
            hasFullDiskAccess = granted
            rescan()
            return
        }
        guard lastScannedAt == nil, !scanning else { return }
        rescan()
    }

    func refreshAuthorizationIfChanged() {
        guard !cleaning else { return }
        let latest = fullDiskAccessProvider()
        guard latest != hasFullDiskAccess else { return }
        hasFullDiskAccess = latest
        if lastScannedAt != nil || scanning {
            rescan()
        }
    }

    func rescan() {
        guard !cleaning else { return }
        scanTask?.cancel()
        let granted = fullDiskAccessProvider()
        hasFullDiskAccess = granted
        scanning = true
        let home = self.home
        let snapshotReader = self.snapshotReader

        scanTask = Task { [weak self] in
            let result = await runDetachedCancellable(priority: .utility) {
                () -> ([CleanupCategory], LocalSnapshotSummary?)? in
                guard let cats = try? StorageCleanupEngine.scanAll(home: home, hasFullDiskAccess: granted)
                else { return nil }
                guard !Task.isCancelled else { return nil }
                let snaps = snapshotReader()
                return (cats, snaps)
            }
            guard !Task.isCancelled, let self else { return }
            if let result {
                self.categories = result.0
                self.localSnapshots = result.1
                self.lastScannedAt = Date()
            }
            self.scanning = false
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        scanning = false
    }

    func toggleItem(categoryID: String, itemID: String) {
        guard !cleaning, let catIdx = categories.firstIndex(where: { $0.id == categoryID }),
            let itemIdx = categories[catIdx].items.firstIndex(where: { $0.id == itemID })
        else { return }
        categories[catIdx].items[itemIdx].selected.toggle()
    }

    func toggleCategory(id: String, selected: Bool, onlyItemIDs: Set<String>? = nil) {
        guard !cleaning, let catIdx = categories.firstIndex(where: { $0.id == id }) else { return }
        for idx in categories[catIdx].items.indices {
            if let onlyItemIDs, !onlyItemIDs.contains(categories[catIdx].items[idx].id) {
                continue
            }
            categories[catIdx].items[idx].selected = selected
        }
    }

    func selectSafeRecommended() {
        guard !cleaning else { return }
        for catIdx in categories.indices {
            for itemIdx in categories[catIdx].items.indices {
                categories[catIdx].items[itemIdx].selected =
                    categories[catIdx].items[itemIdx].safety.defaultSelected
            }
        }
    }

    func deselectAll() {
        guard !cleaning else { return }
        for catIdx in categories.indices {
            for itemIdx in categories[catIdx].items.indices {
                categories[catIdx].items[itemIdx].selected = false
            }
        }
    }

    func cleanSelected(
        mode: StorageDeleteMode,
        onComplete: ((StorageDeleteOutcome) -> Void)? = nil
    ) {
        let targets = selectedItems
        guard !cleaning, !targets.isEmpty else { return }
        scanTask?.cancel()
        scanning = false
        cleaning = true
        cleanProgress = 0
        cleaningItemName = targets.first?.name
        lastOutcome = nil
        let executor = self.executor

        let progressSink: @Sendable (Double, String?) -> Void = { [weak self] fraction, name in
            Task { @MainActor [weak self] in
                self?.cleanProgress = fraction
                self?.cleaningItemName = name
            }
        }

        cleanTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                executor.execute(items: targets, mode: mode) { done, total, name in
                    let fraction = total > 0 ? Double(done) / Double(total) : 1
                    progressSink(fraction, name.isEmpty ? nil : name)
                }
            }.value
            guard let self else { return }
            self.pruneDeletedPaths(outcome.deletedPaths)
            self.cleaning = false
            self.cleanProgress = 1
            self.cleaningItemName = nil
            self.lastOutcome = outcome
            onComplete?(outcome)
        }
    }

    func deleteSingle(
        path: String,
        name: String,
        size: UInt64,
        mode: StorageDeleteMode,
        onComplete: ((StorageDeleteOutcome) -> Void)? = nil
    ) {
        guard !cleaning else { return }
        scanTask?.cancel()
        scanning = false
        cleaning = true
        cleanProgress = 0
        cleaningItemName = name
        let executor = self.executor
        cleanTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                executor.deleteSingle(path: path, name: name, size: size, mode: mode)
            }.value
            guard let self else { return }
            self.pruneDeletedPaths(outcome.deletedPaths)
            self.cleaning = false
            self.cleanProgress = 1
            self.cleaningItemName = nil
            self.lastOutcome = outcome
            onComplete?(outcome)
        }
    }

    private func pruneDeletedPaths(_ deletedPaths: [String]) {
        let matcher = DeletedPathMatcher(paths: deletedPaths)
        guard !matcher.isEmpty else { return }
        for idx in categories.indices {
            categories[idx].items.removeAll { matcher.matches($0.path) }
        }
    }

    func dismissOutcome() {
        lastOutcome = nil
    }
}
