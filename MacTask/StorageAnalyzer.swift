import AppKit
import Darwin
import Foundation

enum FullDiskAccess {
    static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )!

    static var defaultProbePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "\(home)/Library/Safari/CloudTabs.db",
            "\(home)/Library/Safari/Bookmarks.plist",
        ]
    }

    // 这些路径仅受完全磁盘访问权限保护，无权限时内核静默返回 EPERM，绝不触发任何系统弹窗。
    static func probe(paths: [String] = defaultProbePaths) -> Bool {
        for path in paths {
            let fd = Darwin.open(path, O_RDONLY)
            if fd >= 0 {
                Darwin.close(fd)
                return true
            }
        }
        return false
    }

    @MainActor static func openSettings() {
        NSWorkspace.shared.open(settingsURL)
    }
}

struct DiskBreakdown: Equatable, Sendable {
    let total: UInt64
    let strictFree: UInt64
    let importantAvailable: UInt64

    var purgeable: UInt64 {
        importantAvailable > strictFree ? importantAvailable - strictFree : 0
    }

    var actualUsed: UInt64 {
        total > importantAvailable ? total - importantAvailable : 0
    }

    var allocatedUsed: UInt64 {
        total > strictFree ? total - strictFree : 0
    }

    static func read(volumeURL: URL = URL(fileURLWithPath: "/")) -> DiskBreakdown? {
        guard
            let values = try? volumeURL.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
            ]),
            let total = values.volumeTotalCapacity, total > 0,
            let strictFree = values.volumeAvailableCapacity, (0...total).contains(strictFree)
        else { return nil }
        let totalU64 = UInt64(total)
        let strictFreeU64 = UInt64(strictFree)
        let importantRaw = values.volumeAvailableCapacityForImportantUsage.map { max(0, $0) }
        let importantU64 = min(totalU64, max(strictFreeU64, UInt64(importantRaw ?? Int64(strictFree))))
        return DiskBreakdown(total: totalU64, strictFree: strictFreeU64, importantAvailable: importantU64)
    }
}

struct StorageCategorySpec: Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let symbol: String
    let accentHex: UInt32
    let roots: [URL]
    let requiresFullDiskAccess: Bool

    init(
        id: String,
        name: String,
        subtitle: String,
        symbol: String,
        accentHex: UInt32,
        roots: [URL],
        requiresFullDiskAccess: Bool = false
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.symbol = symbol
        self.accentHex = accentHex
        self.roots = roots
        self.requiresFullDiskAccess = requiresFullDiskAccess
    }

    static func defaultSpecs(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [StorageCategorySpec]
    {
        [
            StorageCategorySpec(
                id: "applications",
                name: "应用程序",
                subtitle: "/Applications",
                symbol: "square.grid.2x2.fill",
                accentHex: 0x2574F4,
                roots: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
                requiresFullDiskAccess: false
            ),
            StorageCategorySpec(
                id: "developer",
                name: "开发者数据",
                subtitle: "Xcode 缓存、模拟器与归档",
                symbol: "hammer.fill",
                accentHex: 0x7357F6,
                roots: [home.appendingPathComponent("Library/Developer")],
                requiresFullDiskAccess: false
            ),
            StorageCategorySpec(
                id: "app-data",
                name: "应用数据与容器",
                subtitle: "微信、浏览器、Docker 等应用数据",
                symbol: "shippingbox.fill",
                accentHex: 0x0E9F8F,
                roots: [
                    home.appendingPathComponent("Library/Application Support"),
                    home.appendingPathComponent("Library/Containers"),
                    home.appendingPathComponent("Library/Group Containers"),
                ],
                requiresFullDiskAccess: true
            ),
            StorageCategorySpec(
                id: "caches",
                name: "应用缓存",
                subtitle: "~/Library/Caches",
                symbol: "archivebox.fill",
                accentHex: 0xE5900B,
                roots: [home.appendingPathComponent("Library/Caches")],
                requiresFullDiskAccess: true
            ),
            StorageCategorySpec(
                id: "downloads",
                name: "下载",
                subtitle: "~/Downloads",
                symbol: "arrow.down.circle.fill",
                accentHex: 0x0284C7,
                roots: [home.appendingPathComponent("Downloads")],
                requiresFullDiskAccess: true
            ),
            StorageCategorySpec(
                id: "documents",
                name: "桌面与文稿",
                subtitle: "~/Desktop · ~/Documents",
                symbol: "doc.fill",
                accentHex: 0x6366F1,
                roots: [home.appendingPathComponent("Desktop"), home.appendingPathComponent("Documents")],
                requiresFullDiskAccess: true
            ),
            StorageCategorySpec(
                id: "media",
                name: "影音与图片",
                subtitle: "影片、图片与音乐资料库",
                symbol: "photo.on.rectangle.angled",
                accentHex: 0xEC4899,
                roots: [
                    home.appendingPathComponent("Movies"),
                    home.appendingPathComponent("Pictures"),
                    home.appendingPathComponent("Music"),
                ],
                requiresFullDiskAccess: true
            ),
        ]
    }
}

struct StorageEntry: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let path: String?
    let size: UInt64
    let isDirectory: Bool
    let isPackage: Bool
    let modifiedAt: Date?
    let categoryName: String
    let symbol: String
    let accentHex: UInt32
    let accessDenied: Bool
    let children: [StorageEntry]

    var canDrillDown: Bool {
        !accessDenied && isDirectory && !isPackage && (!children.isEmpty || path != nil)
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(term)
            || subtitle.localizedCaseInsensitiveContains(term)
            || categoryName.localizedCaseInsensitiveContains(term)
            || (path?.localizedCaseInsensitiveContains(term) ?? false)
    }
}

struct StorageBreadcrumb: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let path: String?
    let items: [StorageEntry]
}

enum StorageViewMode: String, CaseIterable, Equatable, Sendable {
    case categories = "分类分布"
    case largeFiles = "大文件排行"
    case cleanup = "空间清理"
}

enum LargeFileSizeFilter: String, CaseIterable, Equatable, Sendable {
    case mb50 = "≥ 50 MB"
    case mb200 = "≥ 200 MB"
    case gb1 = "≥ 1 GB"

    var minBytes: UInt64 {
        switch self {
        case .mb50: 50 * 1_000_000
        case .mb200: 200 * 1_000_000
        case .gb1: 1_000_000_000
        }
    }
}

enum LargeFileTypeFilter: String, CaseIterable, Equatable, Sendable {
    case all = "全部"
    case installer = "安装包"
    case media = "影音"
    case archive = "压缩/镜像"
    case stale = "90天未改"

    private static let installerExts: Set<String> = ["dmg", "pkg", "mpkg", "ipsw"]
    private static let mediaExts: Set<String> = [
        "mp4", "mov", "mkv", "avi", "m4v", "webm", "wav", "flac", "mp3", "m4a", "aac", "prores", "raw",
    ]
    private static let archiveExts: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "iso", "img", "sparseimage", "sparsebundle",
        "qcow2", "vmdk", "vdi",
    ]

    func matches(_ entry: StorageEntry, now: Date = Date()) -> Bool {
        switch self {
        case .all:
            return true
        case .installer:
            let ext = URL(fileURLWithPath: entry.path ?? entry.name).pathExtension.lowercased()
            return Self.installerExts.contains(ext)
        case .media:
            let ext = URL(fileURLWithPath: entry.path ?? entry.name).pathExtension.lowercased()
            return Self.mediaExts.contains(ext)
        case .archive:
            let ext = URL(fileURLWithPath: entry.path ?? entry.name).pathExtension.lowercased()
            return Self.archiveExts.contains(ext)
        case .stale:
            guard let modified = entry.modifiedAt else { return false }
            return now.timeIntervalSince(modified) >= 90 * 86_400
        }
    }
}

enum StorageScanEngine {
    static let defaultLargeFileThreshold: UInt64 = 50 * 1_000_000  // 50 MB
    static let maxLargeItems = 100
    static let maxDirectChildren = 60

    static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .totalFileSizeKey,
        .fileSizeKey,
        .contentModificationDateKey,
    ]

    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "kext", "photoslibrary", "tvlibrary", "musiclibrary",
        "xcarchive", "xcodeproj", "xcworkspace", "playground", "appex", "plugin",
    ]

    static func fileAllocatedSize(from values: URLResourceValues) -> UInt64 {
        if let size = values.totalFileAllocatedSize, size >= 0 { return UInt64(size) }
        if let size = values.fileAllocatedSize, size >= 0 { return UInt64(size) }
        if let size = values.totalFileSize, size >= 0 { return UInt64(size) }
        if let size = values.fileSize, size >= 0 { return UInt64(size) }
        return 0
    }

    static func isTreatedAsPackage(url: URL, values: URLResourceValues) -> Bool {
        if values.isPackage == true { return true }
        return packageExtensions.contains(url.pathExtension.lowercased())
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)) {
            return true
        }
        return false
    }

    static func shortDisplayPath(_ path: String, homePath: String = NSHomeDirectory()) -> String {
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }

    // 遍历某个目录或包，返回精确物理占用字节数，并把符合阈值的大文件/大应用包收进 largeItems。
    static func measureDirectory(
        _ url: URL,
        categoryName: String,
        accentHex: UInt32,
        largeThreshold: UInt64,
        largeItems: inout [StorageEntry],
        collectLargeFiles: Bool,
        visitedCounter: inout Int
    ) throws -> UInt64 {
        let fm = FileManager.default
        guard
            let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsPackageDescendants],
                errorHandler: { _, _ in true }
            )
        else { return 0 }

        var total: UInt64 = 0
        for case let itemURL as URL in enumerator {
            visitedCounter += 1
            if visitedCounter & 255 == 0 {
                try Task.checkCancellation()
            }
            guard let values = try? itemURL.resourceValues(forKeys: resourceKeys) else { continue }
            if values.isSymbolicLink == true { continue }

            let isDir = values.isDirectory == true
            let isPkg = isDir && isTreatedAsPackage(url: itemURL, values: values)

            if isPkg {
                let pkgSize = try measureBundleTree(itemURL, visitedCounter: &visitedCounter)
                total &+= pkgSize
                if collectLargeFiles && pkgSize >= largeThreshold {
                    recordLargeItem(
                        StorageEntry(
                            id: itemURL.path,
                            name: itemURL.lastPathComponent,
                            subtitle: shortDisplayPath(itemURL.deletingLastPathComponent().path),
                            path: itemURL.path,
                            size: pkgSize,
                            isDirectory: true,
                            isPackage: true,
                            modifiedAt: values.contentModificationDate,
                            categoryName: categoryName,
                            symbol: "app.fill",
                            accentHex: accentHex,
                            accessDenied: false,
                            children: []
                        ),
                        into: &largeItems
                    )
                }
                enumerator.skipDescendants()
                continue
            }

            if isDir { continue }

            let fileSize = fileAllocatedSize(from: values)
            total &+= fileSize
            if collectLargeFiles && fileSize >= largeThreshold {
                recordLargeItem(
                    StorageEntry(
                        id: itemURL.path,
                        name: itemURL.lastPathComponent,
                        subtitle: shortDisplayPath(itemURL.deletingLastPathComponent().path),
                        path: itemURL.path,
                        size: fileSize,
                        isDirectory: false,
                        isPackage: false,
                        modifiedAt: values.contentModificationDate,
                        categoryName: categoryName,
                        symbol: "doc.fill",
                        accentHex: accentHex,
                        accessDenied: false,
                        children: []
                    ),
                    into: &largeItems
                )
            }
        }
        return total
    }

    static func measureBundleTree(_ url: URL, visitedCounter: inout Int) throws -> UInt64 {
        let fm = FileManager.default
        guard
            let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                    .fileAllocatedSizeKey, .totalFileSizeKey, .fileSizeKey,
                ],
                options: [],
                errorHandler: { _, _ in true }
            )
        else { return 0 }
        var total: UInt64 = 0
        for case let itemURL as URL in enumerator {
            visitedCounter += 1
            if visitedCounter & 255 == 0 { try Task.checkCancellation() }
            guard
                let values = try? itemURL.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                    .fileAllocatedSizeKey, .totalFileSizeKey, .fileSizeKey,
                ])
            else { continue }
            if values.isSymbolicLink == true || values.isDirectory == true { continue }
            total &+= fileAllocatedSize(from: values)
        }
        return total
    }

    // 扫描单层目录的直接子项（用于分类一级结果和下钻浏览），按大小降序返回。
    static func scanDirectoryChildren(
        _ directoryURL: URL,
        categoryName: String,
        accentHex: UInt32,
        largeThreshold: UInt64,
        largeItems: inout [StorageEntry],
        collectLargeFiles: Bool,
        visitedCounter: inout Int
    ) throws -> (total: UInt64, children: [StorageEntry], denied: Bool) {
        let fm = FileManager.default
        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: []
            )
        } catch {
            if isPermissionError(error) {
                return (0, [], true)
            }
            return (0, [], false)
        }

        var total: UInt64 = 0
        var children: [StorageEntry] = []
        children.reserveCapacity(contents.count)

        for childURL in contents {
            try Task.checkCancellation()
            guard let values = try? childURL.resourceValues(forKeys: resourceKeys) else { continue }
            if values.isSymbolicLink == true { continue }

            let isDir = values.isDirectory == true
            let isPkg = isDir && isTreatedAsPackage(url: childURL, values: values)
            let size: UInt64
            if isPkg {
                size = try measureBundleTree(childURL, visitedCounter: &visitedCounter)
                if collectLargeFiles && size >= largeThreshold {
                    recordLargeItem(
                        StorageEntry(
                            id: childURL.path,
                            name: childURL.lastPathComponent,
                            subtitle: shortDisplayPath(directoryURL.path),
                            path: childURL.path,
                            size: size,
                            isDirectory: true,
                            isPackage: true,
                            modifiedAt: values.contentModificationDate,
                            categoryName: categoryName,
                            symbol: "app.fill",
                            accentHex: accentHex,
                            accessDenied: false,
                            children: []
                        ),
                        into: &largeItems
                    )
                }
            } else if isDir {
                size = try measureDirectory(
                    childURL,
                    categoryName: categoryName,
                    accentHex: accentHex,
                    largeThreshold: largeThreshold,
                    largeItems: &largeItems,
                    collectLargeFiles: collectLargeFiles,
                    visitedCounter: &visitedCounter
                )
            } else {
                size = fileAllocatedSize(from: values)
                if collectLargeFiles && size >= largeThreshold {
                    recordLargeItem(
                        StorageEntry(
                            id: childURL.path,
                            name: childURL.lastPathComponent,
                            subtitle: shortDisplayPath(directoryURL.path),
                            path: childURL.path,
                            size: size,
                            isDirectory: false,
                            isPackage: false,
                            modifiedAt: values.contentModificationDate,
                            categoryName: categoryName,
                            symbol: "doc.fill",
                            accentHex: accentHex,
                            accessDenied: false,
                            children: []
                        ),
                        into: &largeItems
                    )
                }
            }

            total &+= size
            children.append(
                StorageEntry(
                    id: childURL.path,
                    name: childURL.lastPathComponent,
                    subtitle: shortDisplayPath(childURL.path),
                    path: childURL.path,
                    size: size,
                    isDirectory: isDir,
                    isPackage: isPkg,
                    modifiedAt: values.contentModificationDate,
                    categoryName: categoryName,
                    symbol: isPkg ? "app.fill" : (isDir ? "folder.fill" : "doc.fill"),
                    accentHex: accentHex,
                    accessDenied: false,
                    children: []
                )
            )
        }

        children.sort { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if children.count > maxDirectChildren {
            children = Array(children.prefix(maxDirectChildren))
        }
        return (total, children, false)
    }

    static func scanCategory(
        _ spec: StorageCategorySpec,
        hasFullDiskAccess: Bool = true,
        largeThreshold: UInt64,
        largeItems: inout [StorageEntry],
        visitedCounter: inout Int
    ) throws -> StorageEntry {
        // 未授予完全磁盘访问权限时，不触碰受 TCC 保护的目录，避免连续弹出系统确认框。
        if spec.requiresFullDiskAccess && !hasFullDiskAccess {
            return StorageEntry(
                id: spec.id,
                name: spec.name,
                subtitle: "开启「完全磁盘访问权限」后自动统计",
                path: nil,
                size: 0,
                isDirectory: true,
                isPackage: false,
                modifiedAt: nil,
                categoryName: spec.name,
                symbol: spec.symbol,
                accentHex: spec.accentHex,
                accessDenied: true,
                children: []
            )
        }

        var total: UInt64 = 0
        var mergedChildren: [StorageEntry] = []
        var anyAccessible = false
        var anyDenied = false
        let fm = FileManager.default

        for root in spec.roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let result = try scanDirectoryChildren(
                root,
                categoryName: spec.name,
                accentHex: spec.accentHex,
                largeThreshold: largeThreshold,
                largeItems: &largeItems,
                collectLargeFiles: true,
                visitedCounter: &visitedCounter
            )
            if result.denied {
                anyDenied = true
            } else {
                anyAccessible = true
                total &+= result.total
                mergedChildren.append(contentsOf: result.children)
            }
        }

        mergedChildren.sort { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if mergedChildren.count > maxDirectChildren {
            mergedChildren = Array(mergedChildren.prefix(maxDirectChildren))
        }

        let singleRootPath = spec.roots.count == 1 ? spec.roots[0].path : nil
        return StorageEntry(
            id: spec.id,
            name: spec.name,
            subtitle: anyDenied && !anyAccessible ? "未授予访问权限" : spec.subtitle,
            path: singleRootPath,
            size: total,
            isDirectory: true,
            isPackage: false,
            modifiedAt: nil,
            categoryName: spec.name,
            symbol: spec.symbol,
            accentHex: spec.accentHex,
            accessDenied: anyDenied && !anyAccessible,
            children: mergedChildren
        )
    }

    static func recordLargeItem(_ item: StorageEntry, into list: inout [StorageEntry]) {
        if list.count < maxLargeItems {
            list.append(item)
            list.sort { $0.size > $1.size }
            return
        }
        guard let smallest = list.last, item.size > smallest.size else { return }
        list[list.count - 1] = item
        list.sort { $0.size > $1.size }
    }

    // 根据实际占用减去已扫描分类，补齐「系统及其他占用」，使所有分类之和对齐总磁盘已用空间。
    static func finalizeCategories(
        _ scanned: [StorageEntry], breakdown: DiskBreakdown?, hasFullDiskAccess: Bool = true
    ) -> [StorageEntry] {
        var result = scanned
        if let breakdown {
            let scannedSum = scanned.reduce(UInt64(0)) { $0 &+ $1.size }
            let baseline = breakdown.actualUsed
            if baseline > scannedSum {
                let remainder = baseline - scannedSum
                result.append(
                    StorageEntry(
                        id: "system-other",
                        name: hasFullDiskAccess ? "系统及其他数据" : "未授权目录及系统数据",
                        subtitle: hasFullDiskAccess
                            ? "macOS 系统、隐藏缓存与未授权目录"
                            : "包含尚未授权扫描的目录及 macOS 系统占用",
                        path: nil,
                        size: remainder,
                        isDirectory: false,
                        isPackage: false,
                        modifiedAt: nil,
                        categoryName: hasFullDiskAccess ? "系统及其他数据" : "未授权目录及系统数据",
                        symbol: "gearshape.2.fill",
                        accentHex: 0x64748B,
                        accessDenied: false,
                        children: []
                    )
                )
            }
        }
        result.sort { lhs, rhs in
            if lhs.accessDenied != rhs.accessDenied { return !lhs.accessDenied }
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return result
    }
}

func runDetachedCancellable<T: Sendable>(
    priority: TaskPriority = .utility,
    operation: @escaping @Sendable () -> T
) async -> T {
    let task = Task.detached(priority: priority) {
        operation()
    }
    return await withTaskCancellationHandler {
        await task.value
    } onCancel: {
        task.cancel()
    }
}

@MainActor
@Observable
final class StorageAnalyzer {
    private(set) var breakdown: DiskBreakdown?
    private(set) var hasFullDiskAccess: Bool
    private(set) var categories: [StorageEntry] = []
    private(set) var largeFiles: [StorageEntry] = []
    private(set) var scanning = false
    private(set) var progress: Double = 0
    private(set) var scanningLabel: String?
    private(set) var lastScannedAt: Date?
    private(set) var breadcrumbs: [StorageBreadcrumb] = []
    private(set) var loadingSubfolder = false
    var mode: StorageViewMode = .categories
    var largeSizeFilter: LargeFileSizeFilter = .mb50
    var largeTypeFilter: LargeFileTypeFilter = .all

    @ObservationIgnored private let specs: [StorageCategorySpec]
    @ObservationIgnored private let breakdownProvider: @Sendable () -> DiskBreakdown?
    @ObservationIgnored private let fullDiskAccessProvider: @Sendable () -> Bool
    @ObservationIgnored private let largeFileThreshold: UInt64
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var scanTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var drillTask: Task<Void, Never>?

    init(
        specs: [StorageCategorySpec] = StorageCategorySpec.defaultSpecs(),
        breakdownProvider: @escaping @Sendable () -> DiskBreakdown? = { DiskBreakdown.read() },
        fullDiskAccessProvider: @escaping @Sendable () -> Bool = { FullDiskAccess.probe() },
        largeFileThreshold: UInt64 = StorageScanEngine.defaultLargeFileThreshold,
        notificationCenter: NotificationCenter = .default,
        observeAppActivation: Bool = true
    ) {
        self.specs = specs
        self.breakdownProvider = breakdownProvider
        self.fullDiskAccessProvider = fullDiskAccessProvider
        self.largeFileThreshold = largeFileThreshold
        self.notificationCenter = notificationCenter
        self.breakdown = breakdownProvider()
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

    deinit {
        if let activeObserver {
            notificationCenter.removeObserver(activeObserver)
        }
        scanTask?.cancel()
        drillTask?.cancel()
    }

    var currentItems: [StorageEntry] {
        breadcrumbs.last?.items ?? categories
    }

    func ensureScanned() {
        breakdown = breakdownProvider()
        let latestAccess = fullDiskAccessProvider()
        if latestAccess != hasFullDiskAccess {
            hasFullDiskAccess = latestAccess
            rescan()
            return
        }
        guard lastScannedAt == nil, !scanning else { return }
        rescan()
    }

    func refreshAuthorizationIfChanged() {
        let latest = fullDiskAccessProvider()
        guard latest != hasFullDiskAccess else { return }
        hasFullDiskAccess = latest
        if lastScannedAt != nil || scanning {
            rescan()
        }
    }

    func openFullDiskAccessSettings() {
        FullDiskAccess.openSettings()
    }

    func rescan() {
        scanTask?.cancel()
        drillTask?.cancel()
        breadcrumbs = []
        loadingSubfolder = false
        breakdown = breakdownProvider()
        let granted = fullDiskAccessProvider()
        hasFullDiskAccess = granted
        scanning = true
        progress = 0
        scanningLabel = specs.first?.name
        let specs = self.specs
        let threshold = self.largeFileThreshold
        let breakdownProvider = self.breakdownProvider

        scanTask = Task { [weak self] in
            let currentBreakdown = await runDetachedCancellable(priority: .utility) { breakdownProvider() }
            guard !Task.isCancelled, let self else { return }
            self.breakdown = currentBreakdown

            var accumulated: [StorageEntry] = []
            var largeItems: [StorageEntry] = []
            let totalCount = max(1, specs.count)

            for (index, spec) in specs.enumerated() {
                guard !Task.isCancelled else { return }
                self.scanningLabel = spec.name
                let existingLarge = largeItems
                let step = await runDetachedCancellable(priority: .utility) {
                    () -> (StorageEntry, [StorageEntry])? in
                    var localLarge = existingLarge
                    var counter = 0
                    do {
                        let entry = try StorageScanEngine.scanCategory(
                            spec,
                            hasFullDiskAccess: granted,
                            largeThreshold: threshold,
                            largeItems: &localLarge,
                            visitedCounter: &counter
                        )
                        return (entry, localLarge)
                    } catch {
                        return nil
                    }
                }

                guard !Task.isCancelled, let step else { return }
                accumulated.append(step.0)
                largeItems = step.1
                self.categories = accumulated.sorted {
                    if $0.accessDenied != $1.accessDenied { return !$0.accessDenied }
                    return $0.size > $1.size
                }
                self.largeFiles = largeItems
                self.progress = Double(index + 1) / Double(totalCount)
            }

            guard !Task.isCancelled else { return }
            self.categories = StorageScanEngine.finalizeCategories(
                accumulated, breakdown: self.breakdown, hasFullDiskAccess: granted)
            self.largeFiles = largeItems
            self.scanning = false
            self.scanningLabel = nil
            self.progress = 1
            self.lastScannedAt = Date()
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        drillTask?.cancel()
        drillTask = nil
        scanning = false
        loadingSubfolder = false
        scanningLabel = nil
    }

    func drillInto(_ entry: StorageEntry) {
        guard entry.canDrillDown else { return }
        if !entry.children.isEmpty {
            breadcrumbs.append(
                StorageBreadcrumb(id: entry.id, title: entry.name, path: entry.path, items: entry.children)
            )
            return
        }
        guard let path = entry.path else { return }
        drillTask?.cancel()
        loadingSubfolder = true
        let url = URL(fileURLWithPath: path)
        let threshold = self.largeFileThreshold
        drillTask = Task { [weak self] in
            let scanned = await runDetachedCancellable(priority: .utility) { () -> [StorageEntry]? in
                var dummyLarge: [StorageEntry] = []
                var counter = 0
                do {
                    let result = try StorageScanEngine.scanDirectoryChildren(
                        url,
                        categoryName: entry.categoryName,
                        accentHex: entry.accentHex,
                        largeThreshold: threshold,
                        largeItems: &dummyLarge,
                        collectLargeFiles: false,
                        visitedCounter: &counter
                    )
                    return result.children
                } catch {
                    return nil
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.loadingSubfolder = false
            if let scanned {
                self.breadcrumbs.append(
                    StorageBreadcrumb(id: entry.id, title: entry.name, path: entry.path, items: scanned)
                )
            }
        }
    }

    func popToRoot() {
        drillTask?.cancel()
        loadingSubfolder = false
        breadcrumbs = []
    }

    func popToBreadcrumb(id: String) {
        drillTask?.cancel()
        loadingSubfolder = false
        guard let index = breadcrumbs.firstIndex(where: { $0.id == id }) else { return }
        breadcrumbs = Array(breadcrumbs.prefix(index + 1))
    }

    func filteredLargeFiles(
        query: String,
        sizeFilter: LargeFileSizeFilter? = nil,
        typeFilter: LargeFileTypeFilter? = nil,
        now: Date = Date()
    ) -> [StorageEntry] {
        let minBytes = (sizeFilter ?? largeSizeFilter).minBytes
        let type = typeFilter ?? largeTypeFilter
        return largeFiles.filter { entry in
            entry.size >= minBytes && type.matches(entry, now: now) && entry.matches(query)
        }
    }

    func analyzeDirectory(_ directoryURL: URL) {
        mode = .categories
        drillTask?.cancel()
        breadcrumbs = []
        loadingSubfolder = true
        let threshold = self.largeFileThreshold
        let title = StorageScanEngine.shortDisplayPath(directoryURL.path)
        let path = directoryURL.path
        drillTask = Task { [weak self] in
            let scanned = await runDetachedCancellable(priority: .utility) { () -> [StorageEntry]? in
                var dummyLarge: [StorageEntry] = []
                var counter = 0
                do {
                    let result = try StorageScanEngine.scanDirectoryChildren(
                        directoryURL,
                        categoryName: title,
                        accentHex: 0x0E9F8F,
                        largeThreshold: threshold,
                        largeItems: &dummyLarge,
                        collectLargeFiles: false,
                        visitedCounter: &counter
                    )
                    return result.children
                } catch {
                    return nil
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.loadingSubfolder = false
            if let scanned {
                self.breadcrumbs = [
                    StorageBreadcrumb(id: "custom:\(path)", title: title, path: path, items: scanned)
                ]
            }
        }
    }

    func applyDeletedPaths(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        var normalized = Set<String>()
        for raw in deletedPaths {
            let norm = StorageDeleteGuard.normalize(raw)
            if !norm.isEmpty {
                normalized.insert(norm)
                let resolved = StorageDeleteGuard.normalize(
                    URL(fileURLWithPath: norm).resolvingSymlinksInPath().path)
                if !resolved.isEmpty { normalized.insert(resolved) }
            }
        }
        func isAffected(_ path: String?) -> Bool {
            guard let path else { return false }
            let norm = StorageDeleteGuard.normalize(path)
            let resolved = StorageDeleteGuard.normalize(
                URL(fileURLWithPath: norm).resolvingSymlinksInPath().path)
            for candidate in [norm, resolved] {
                if normalized.contains(candidate) { return true }
                if normalized.contains(where: { candidate.hasPrefix($0 + "/") }) { return true }
            }
            return false
        }

        largeFiles.removeAll { isAffected($0.path) }
        for index in breadcrumbs.indices {
            let old = breadcrumbs[index]
            let filtered = old.items.filter { !isAffected($0.path) }
            if filtered.count != old.items.count {
                breadcrumbs[index] = StorageBreadcrumb(
                    id: old.id, title: old.title, path: old.path, items: filtered)
            }
        }
        for index in categories.indices {
            let cat = categories[index]
            let removedChildren = cat.children.filter { isAffected($0.path) }
            if !removedChildren.isEmpty {
                let removedSize = removedChildren.reduce(UInt64(0)) { $0 &+ $1.size }
                let remaining = cat.children.filter { !isAffected($0.path) }
                categories[index] = StorageEntry(
                    id: cat.id,
                    name: cat.name,
                    subtitle: cat.subtitle,
                    path: cat.path,
                    size: cat.size > removedSize ? cat.size - removedSize : 0,
                    isDirectory: cat.isDirectory,
                    isPackage: cat.isPackage,
                    modifiedAt: cat.modifiedAt,
                    categoryName: cat.categoryName,
                    symbol: cat.symbol,
                    accentHex: cat.accentHex,
                    accessDenied: cat.accessDenied,
                    children: remaining
                )
            }
        }
        breakdown = breakdownProvider()
    }

    func revealInFinder(_ entry: StorageEntry) {
        guard let path = entry.path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
