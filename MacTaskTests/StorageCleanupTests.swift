import AppKit
import Darwin
import Foundation
import Testing

@testable import MacTask

struct StorageCleanupTests {
    @MainActor private func waitUntil(
        timeout: Duration = .seconds(5), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    @Test func deleteGuardBlocksProtectedPathsSymlinksCoreCachesAndRunningApps() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("mactask-guard-\(UUID().uuidString)")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("Home")
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        // 空路径、系统根、受保护系统前缀均不可删除。
        #expect(!StorageDeleteGuard.validateDeletion(path: "   ", homePath: fakeHome.path).isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: "/", homePath: fakeHome.path).isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(path: "/System/Library/CoreServices", homePath: fakeHome.path)
                .isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: "/usr/bin/ls", homePath: fakeHome.path).isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: "/Applications", homePath: fakeHome.path).isAllowed)

        // 用户主目录及核心容器目录本身不可删，但其中普通子项允许删除。
        #expect(!StorageDeleteGuard.validateDeletion(path: fakeHome.path, homePath: fakeHome.path).isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(path: fakeHome.path + "/Desktop", homePath: fakeHome.path)
                .isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(path: fakeHome.path + "/Library/Caches", homePath: fakeHome.path)
                .isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(path: fakeHome.path + "/.Trash", homePath: fakeHome.path)
                .isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(
                path: fakeHome.path + "/Library/Developer/Xcode/DerivedData", homePath: fakeHome.path
            ).isAllowed)
        #expect(
            StorageDeleteGuard.validateDeletion(path: fakeHome.path + "/Desktop/temp.txt", homePath: fakeHome.path)
                .isAllowed)
        #expect(
            StorageDeleteGuard.validateDeletion(path: fakeHome.path + "/.Trash/old.bin", homePath: fakeHome.path)
                .isAllowed)

        // 受保护苹果核心同步缓存被拦截，普通应用缓存允许。
        let birdCache = fakeHome.path + "/Library/Caches/com.apple.bird"
        let cloudSub = fakeHome.path + "/Library/Caches/CloudKit/sub"
        let normalCache = fakeHome.path + "/Library/Caches/com.demo.browser"
        #expect(!StorageDeleteGuard.validateDeletion(path: birdCache, homePath: fakeHome.path).isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: cloudSub, homePath: fakeHome.path).isAllowed)
        #expect(StorageDeleteGuard.validateDeletion(path: normalCache, homePath: fakeHome.path).isAllowed)

        // 符号链接穿透到系统受保护路径必须被拦截。
        let linkToSystem = tempRoot.appendingPathComponent("sneaky-link")
        try fm.createSymbolicLink(at: linkToSystem, withDestinationURL: URL(fileURLWithPath: "/System"))
        let linkCheck = StorageDeleteGuard.validateDeletion(path: linkToSystem.path, homePath: fakeHome.path)
        #expect(!linkCheck.isAllowed && linkCheck.reason != nil)

        // 正在运行的 .app 阻止删除；未运行的 .app 允许。
        let runningApp = "/Applications/RunningDemo.app"
        let stoppedApp = "/Applications/StoppedDemo.app"
        #expect(
            !StorageDeleteGuard.validateDeletion(
                path: runningApp, homePath: fakeHome.path, runningAppPaths: [runningApp]
            ).isAllowed)
        #expect(
            StorageDeleteGuard.validateDeletion(
                path: stoppedApp, homePath: fakeHome.path, runningAppPaths: [runningApp]
            ).isAllowed)
        #expect(StorageDeleteMode.moveToTrash.label == "移入废纸篓")
        #expect(StorageDeleteMode.deletePermanently.label == "直接彻底删除")
        // 线程安全 Darwin 枚举运行中 .app 路径冒烟测试（不触碰 AppKit/CGS）。
        let liveApps = StorageDeleteGuard.runningAppBundlePaths()
        #expect(liveApps.allSatisfy { $0.hasSuffix(".app") })
    }

    @Test func cleanupEngineScansAllSixCategoriesRespectsSafetyAndFDA() throws {
        let fm = FileManager.default
        let fakeHome = fm.temporaryDirectory.appendingPathComponent("mactask-cleanhome-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: fakeHome) }

        func writeFile(_ rel: String, bytes: Int) throws -> URL {
            let url = fakeHome.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0xAB, count: bytes).write(to: url)
            return url
        }

        _ = try writeFile(".Trash/deleted.dat", bytes: 40_000)
        _ = try writeFile("Library/Caches/com.demo.app/cache.bin", bytes: 60_000)
        _ = try writeFile("Library/Caches/com.apple.bird/protected.db", bytes: 90_000)
        _ = try writeFile("Library/Caches/Homebrew/curl.bottle.tar.gz", bytes: 80_000)
        _ = try writeFile("Library/Logs/demo.log", bytes: 20_000)
        _ = try writeFile("Library/Application Support/CrashReporter/app.ips", bytes: 15_000)
        _ = try writeFile("Downloads/Installer.dmg", bytes: 120_000)
        _ = try writeFile("Downloads/keep-me.pdf", bytes: 120_000)
        _ = try writeFile("Library/Developer/Xcode/DerivedData/Proj-123/index.o", bytes: 70_000)
        _ = try writeFile("Library/Developer/Xcode/Archives/Release.xcarchive/app", bytes: 110_000)
        _ = try writeFile(".npm/_cacache/index", bytes: 30_000)
        _ = try writeFile(".cache/huggingface/weights.bin", bytes: 200_000)

        // 1. 未授完全磁盘访问权限时：受保护分类标记 accessDenied，日志与开发缓存仍可扫描。
        let noFDA = try StorageCleanupEngine.scanAll(home: fakeHome, hasFullDiskAccess: false)
        #expect(noFDA.count == 6)
        #expect(noFDA.first { $0.id == "trash" }?.accessDenied == true)
        #expect(noFDA.first { $0.id == "user-caches" }?.accessDenied == true)
        #expect(noFDA.first { $0.id == "installers" }?.accessDenied == true)
        #expect(noFDA.first { $0.id == "user-logs" }?.items.count == 2)

        // 2. 已授完全磁盘访问权限时：6 组精准归类，保护白名单生效，caution 项默认不勾选。
        let full = try StorageCleanupEngine.scanAll(home: fakeHome, hasFullDiskAccess: true)
        let trashCat = try #require(full.first { $0.id == "trash" })
        #expect(trashCat.items.count == 1 && trashCat.items[0].isTrashContent && trashCat.allSelected)

        let cacheCat = try #require(full.first { $0.id == "user-caches" })
        #expect(cacheCat.items.map(\.name) == ["com.demo.app"])
        #expect(!cacheCat.items.contains { $0.name == "com.apple.bird" || $0.name == "Homebrew" })

        let installerCat = try #require(full.first { $0.id == "installers" })
        #expect(installerCat.items.map(\.name) == ["Installer.dmg"])

        let xcodeCat = try #require(full.first { $0.id == "xcode" })
        let derived = try #require(xcodeCat.items.first { $0.name == "Proj-123" })
        let archive = try #require(xcodeCat.items.first { $0.name == "Release.xcarchive" })
        #expect(derived.selected && derived.safety == .developer)
        #expect(!archive.selected && archive.safety == .caution)
        #expect(xcodeCat.partiallySelected)

        let pkgCat = try #require(full.first { $0.id == "pkg-caches" })
        #expect(pkgCat.items.contains { $0.name.contains("Homebrew") && $0.selected })
        #expect(pkgCat.items.contains { $0.name.contains("npm") && $0.selected })
        let hf = try #require(pkgCat.items.first { $0.name.contains("HuggingFace") })
        #expect(!hf.selected && hf.safety == .caution)

        // LocalSnapshotSummary 解析与实时读取烟雾测试。
        let parsed = LocalSnapshotSummary.parse(
            """
            Snapshots for disk /:
            com.apple.TimeMachine.2026-12-18-090000.local
            com.apple.os.update-ABCDEF
            other line
            """
        )
        #expect(parsed.count == 2)
        _ = LocalSnapshotSummary.readLive()
    }

    @MainActor @Test func executorAndCleanerControllerHandleTrashPermanentAndLiveRemoval() async throws {
        let fm = FileManager.default
        let rawHome = fm.temporaryDirectory.appendingPathComponent("mactask-exec-\(UUID().uuidString)")
        try fm.createDirectory(at: rawHome.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: rawHome.appendingPathComponent("Library/Logs"), withIntermediateDirectories: true)
        let fakeHome = rawHome.resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: fakeHome) }

        let trashFile = fakeHome.appendingPathComponent(".Trash/t1.bin")
        let logFile = fakeHome.appendingPathComponent("Library/Logs/a.log")
        let lockedLog = fakeHome.appendingPathComponent("Library/Logs/locked.log")
        try Data(repeating: 1, count: 16_384).write(to: trashFile)
        try Data(repeating: 2, count: 32_768).write(to: logFile)
        try Data(repeating: 3, count: 8_192).write(to: lockedLog)

        final class OpsRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var trashed: [String] = []
            var removed: [String] = []
            var failPath: String?
            func trash(_ url: URL) throws {
                try lock.withLock {
                    if url.path == failPath {
                        throw NSError(domain: "CleanTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件被占用"])
                    }
                    trashed.append(url.path)
                }
            }
            func remove(_ url: URL) throws {
                try lock.withLock {
                    if url.path == failPath {
                        throw NSError(domain: "CleanTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件被占用"])
                    }
                    removed.append(url.path)
                }
            }
            func snapshot() -> (trashed: [String], removed: [String]) {
                lock.withLock { (trashed, removed) }
            }
        }

        let ops = OpsRecorder()
        ops.failPath = lockedLog.path
        let mockExec = StorageCleanupExecutor(
            homePath: fakeHome.path,
            trashItem: { try ops.trash($0) },
            removeItem: { try ops.remove($0) },
            runningAppsProvider: { [] }
        )

        // 1. 移入废纸篓模式：普通日志走 trashItem，废纸篓内文件直接走 removeItem，被占用与受保护项跳过。
        let items = [
            CleanupItem(
                id: trashFile.path, name: "t1.bin", path: trashFile.path, size: 16_384, modifiedAt: nil,
                isDirectory: false, isTrashContent: true, safety: .safe, note: "", selected: true),
            CleanupItem(
                id: logFile.path, name: "a.log", path: logFile.path, size: 32_768, modifiedAt: nil,
                isDirectory: false, isTrashContent: false, safety: .safe, note: "", selected: true),
            CleanupItem(
                id: lockedLog.path, name: "locked.log", path: lockedLog.path, size: 8_192, modifiedAt: nil,
                isDirectory: false, isTrashContent: false, safety: .safe, note: "", selected: true),
            CleanupItem(
                id: "/System", name: "System", path: "/System", size: 1_000, modifiedAt: nil,
                isDirectory: true, isTrashContent: false, safety: .safe, note: "", selected: true),
        ]
        let trashOutcome = mockExec.execute(items: items, mode: .moveToTrash)
        #expect(trashOutcome.deletedCount == 2)
        #expect(trashOutcome.freedBytes == 49_152)
        #expect(trashOutcome.skipped.count == 2)
        #expect(trashOutcome.summaryText.contains("移入废纸篓"))
        #expect(trashOutcome.summaryText.contains("跳过 2 项"))
        #expect(trashOutcome.pillText.contains("已释放"))
        let recorded = ops.snapshot()
        #expect(recorded.trashed == [logFile.path])
        #expect(recorded.removed == [trashFile.path])

        // 全部失败/空结果文案分支。
        let allBlocked = mockExec.execute(items: [items[3]], mode: .deletePermanently)
        #expect(allBlocked.deletedCount == 0 && allBlocked.pillText == "清理受阻")
        #expect(mockExec.execute(items: [], mode: .deletePermanently).summaryText.contains("未选择"))

        // 2. 真实文件系统删除验证（deleteSingle 彻底删除真实文件）。
        let realExec = StorageCleanupExecutor(homePath: fakeHome.path, runningAppsProvider: { [] })
        let realOutcome = realExec.deleteSingle(
            path: lockedLog.path, name: "locked.log", size: 8_192, mode: .deletePermanently)
        #expect(realOutcome.deletedCount == 1 && !fm.fileExists(atPath: lockedLog.path))

        // 3. StorageCleaner 控制器完整生命周期：扫描、勾选、清空所选、单条删除与取消。
        let cleaner = StorageCleaner(
            home: fakeHome,
            fullDiskAccessProvider: { true },
            executor: realExec,
            snapshotReader: { LocalSnapshotSummary(count: 1, names: ["com.apple.TimeMachine.1"]) }
        )
        cleaner.ensureScanned()
        try await waitUntil { !cleaner.scanning && cleaner.lastScannedAt != nil }
        #expect(cleaner.localSnapshots?.count == 1)
        #expect(cleaner.selectedCount == 2)
        #expect(cleaner.totalReclaimableBytes >= 49_152)
        #expect(!cleaner.selectedAllInTrash)

        cleaner.deselectAll()
        #expect(cleaner.selectedCount == 0)
        cleaner.selectSafeRecommended()
        #expect(cleaner.selectedCount == 2)
        cleaner.toggleCategory(id: "user-logs", selected: false)
        #expect(cleaner.selectedAllInTrash)
        let scannedLogID = try #require(
            cleaner.categories.first { $0.id == "user-logs" }?.items.first { $0.name == "a.log" }?.id)
        cleaner.toggleItem(categoryID: "user-logs", itemID: scannedLogID)
        #expect(cleaner.selectedCount == 2)

        var completedOutcome: StorageDeleteOutcome?
        cleaner.cleanSelected(mode: .deletePermanently) { outcome in
            completedOutcome = outcome
        }
        try await waitUntil { !cleaner.cleaning && cleaner.lastOutcome != nil }
        #expect(completedOutcome?.deletedCount == 2)
        #expect(!fm.fileExists(atPath: trashFile.path))
        #expect(!fm.fileExists(atPath: logFile.path))
        cleaner.dismissOutcome()
        #expect(cleaner.lastOutcome == nil)
        cleaner.cancel()
    }

    @MainActor @Test func analyzerCustomDirectoryLargeFileFiltersAndInPlaceRemoval() async throws {
        let fm = FileManager.default
        let rawDir = fm.temporaryDirectory.appendingPathComponent("mactask-customdir-\(UUID().uuidString)")
        let rawHidden = rawDir.appendingPathComponent(".hidden-cache")
        try fm.createDirectory(at: rawHidden, withIntermediateDirectories: true)
        let dir = rawDir.resolvingSymlinksInPath()
        let hidden = dir.appendingPathComponent(".hidden-cache")
        defer { try? fm.removeItem(at: dir) }

        let hiddenBlob = hidden.appendingPathComponent("blob.bin")
        try Data(repeating: 0x55, count: 65_536).write(to: hiddenBlob)
        let dmgFile = dir.appendingPathComponent("App.dmg")
        try Data(repeating: 0x66, count: 131_072).write(to: dmgFile)

        // LargeFileSizeFilter & LargeFileTypeFilter 全分支。
        let now = Date()
        let oldDate = now.addingTimeInterval(-100 * 86_400)
        let installerEntry = StorageEntry(
            id: dmgFile.path, name: "App.dmg", subtitle: "~", path: dmgFile.path, size: 1_200_000_000,
            isDirectory: false, isPackage: false, modifiedAt: now, categoryName: "下载",
            symbol: "doc.fill", accentHex: 0x0, accessDenied: false, children: [])
        let videoEntry = StorageEntry(
            id: "/tmp/v.mp4", name: "v.mp4", subtitle: "~", path: "/tmp/v.mp4", size: 250_000_000,
            isDirectory: false, isPackage: false, modifiedAt: oldDate, categoryName: "影音",
            symbol: "doc.fill", accentHex: 0x0, accessDenied: false, children: [])
        let zipEntry = StorageEntry(
            id: "/tmp/a.zip", name: "a.zip", subtitle: "~", path: "/tmp/a.zip", size: 60_000_000,
            isDirectory: false, isPackage: false, modifiedAt: now, categoryName: "文稿",
            symbol: "doc.fill", accentHex: 0x0, accessDenied: false, children: [])

        #expect(LargeFileTypeFilter.all.matches(installerEntry, now: now))
        #expect(LargeFileTypeFilter.installer.matches(installerEntry, now: now))
        #expect(!LargeFileTypeFilter.installer.matches(videoEntry, now: now))
        #expect(LargeFileTypeFilter.media.matches(videoEntry, now: now))
        #expect(LargeFileTypeFilter.archive.matches(zipEntry, now: now))
        #expect(LargeFileTypeFilter.stale.matches(videoEntry, now: now))
        #expect(!LargeFileTypeFilter.stale.matches(installerEntry, now: now))
        #expect(LargeFileSizeFilter.mb50.minBytes == 50_000_000)
        #expect(LargeFileSizeFilter.mb200.minBytes == 200_000_000)
        #expect(LargeFileSizeFilter.gb1.minBytes == 1_000_000_000)

        // 自定义目录深度分析（能看到 .hidden-cache 隐藏目录）与删除后原地刷新。
        let analyzer = StorageAnalyzer(
            specs: [
                StorageCategorySpec(
                    id: "dir", name: "测试", subtitle: "", symbol: "folder.fill", accentHex: 0x0, roots: [dir])
            ],
            breakdownProvider: {
                DiskBreakdown(total: 10_000_000, strictFree: 2_000_000, importantAvailable: 3_000_000)
            },
            fullDiskAccessProvider: { true },
            largeFileThreshold: 50_000,
            observeAppActivation: false
        )
        analyzer.ensureScanned()
        try await waitUntil { !analyzer.scanning && analyzer.lastScannedAt != nil }
        #expect(analyzer.largeFiles.contains { $0.name == "App.dmg" })
        #expect(analyzer.filteredLargeFiles(query: "dmg", sizeFilter: .mb50, typeFilter: .installer).isEmpty)

        analyzer.analyzeDirectory(dir)
        try await waitUntil { !analyzer.loadingSubfolder && analyzer.breadcrumbs.count == 1 }
        #expect(analyzer.currentItems.contains { $0.name == ".hidden-cache" })
        #expect(analyzer.currentItems.contains { $0.name == "App.dmg" })

        // 即便传入 /var 软链形式路径，applyDeletedPaths 也能归一化匹配移除 /private/var 扫描条目。
        analyzer.applyDeletedPaths([dmgFile.path])
        #expect(!analyzer.currentItems.contains { $0.name == "App.dmg" })
        #expect(!analyzer.largeFiles.contains { $0.name == "App.dmg" })
    }

    @MainActor @Test func cancellingStorageAnalyzerAndCleanerPropagatesToDetachedDiskWork() async throws {
        final class CancelProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var entered = false
            private var sawCancellation = false
            private var callCount = 0

            func markEnteredAndWaitForCancel() -> Bool {
                let shouldBlock = lock.withLock { () -> Bool in
                    callCount += 1
                    // Skip initial synchronous init() call; block on the detached rescan call.
                    guard callCount >= 3 else { return false }
                    entered = true
                    return true
                }
                guard shouldBlock else { return false }
                let deadline = ContinuousClock.now + .milliseconds(800)
                while ContinuousClock.now < deadline {
                    if Task.isCancelled {
                        lock.withLock { sawCancellation = true }
                        return true
                    }
                    usleep(5_000)
                }
                return false
            }

            var hasEntered: Bool { lock.withLock { entered } }
            var didSeeCancellation: Bool { lock.withLock { sawCancellation } }
        }

        let analyzerProbe = CancelProbe()
        let analyzer = StorageAnalyzer(
            specs: [],
            breakdownProvider: {
                _ = analyzerProbe.markEnteredAndWaitForCancel()
                return nil
            },
            fullDiskAccessProvider: { true },
            observeAppActivation: false
        )
        analyzer.rescan()
        try await waitUntil { analyzerProbe.hasEntered }
        analyzer.cancelScan()
        try await waitUntil(timeout: .seconds(1)) { analyzerProbe.didSeeCancellation }
        #expect(analyzerProbe.didSeeCancellation)

        let fm = FileManager.default
        let emptyHome = fm.temporaryDirectory.appendingPathComponent("mactask-cancel-\(UUID().uuidString)")
        try fm.createDirectory(at: emptyHome, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: emptyHome) }

        final class CleanerProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var entered = false
            private var sawCancellation = false

            func waitForCancel() {
                lock.withLock { entered = true }
                let deadline = ContinuousClock.now + .milliseconds(800)
                while ContinuousClock.now < deadline {
                    if Task.isCancelled {
                        lock.withLock { sawCancellation = true }
                        return
                    }
                    usleep(5_000)
                }
            }

            var hasEntered: Bool { lock.withLock { entered } }
            var didSeeCancellation: Bool { lock.withLock { sawCancellation } }
        }

        let cleanerProbe = CleanerProbe()
        let cleaner = StorageCleaner(
            home: emptyHome,
            fullDiskAccessProvider: { false },
            snapshotReader: {
                cleanerProbe.waitForCancel()
                return nil
            }
        )
        cleaner.rescan()
        try await waitUntil { cleanerProbe.hasEntered }
        cleaner.cancel()
        try await waitUntil(timeout: .seconds(1)) { cleanerProbe.didSeeCancellation }
        #expect(cleanerProbe.didSeeCancellation)
    }

    @MainActor @Test func deleteGuardHardeningTrashSymlinkAndCleanerStateGuards() async throws {
        let fm = FileManager.default
        let rawRoot = fm.temporaryDirectory.appendingPathComponent("mactask-issue7-\(UUID().uuidString)")
        try fm.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rawRoot) }

        let fakeHome = rawRoot.appendingPathComponent("Home")
        try fm.createDirectory(
            at: fakeHome.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: fakeHome.appendingPathComponent("Library/Caches/com.demo.nested/sub"),
            withIntermediateDirectories: true)

        // 1. 系统配置/设备/根级 /private 目录、大小写变体与运行中应用子路径均必须被拦下。
        #expect(!StorageDeleteGuard.validateDeletion(path: "/etc/hosts", homePath: fakeHome.path).isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(path: "/private/etc/hosts", homePath: fakeHome.path).isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: "/dev/null", homePath: fakeHome.path).isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: "/private/var", homePath: fakeHome.path).isAllowed)
        #expect(!StorageDeleteGuard.validateDeletion(path: "/private/tmp", homePath: fakeHome.path).isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(
                path: fakeHome.path + "/Library/Caches/CLOUDKIT/sub", homePath: fakeHome.path
            ).isAllowed)
        #expect(
            !StorageDeleteGuard.validateDeletion(
                path: "/Applications/RunningDemo.app/Contents/MacOS/RunningDemo",
                homePath: fakeHome.path,
                runningAppPaths: ["/Applications/RunningDemo.app"]
            ).isAllowed)

        // 2. deleteSingle 在 homePath 含软链（/var -> /private/var）而目标为真实路径时，仍应识别为废纸篓内容走 removeItem。
        let resolvedHome = fakeHome.resolvingSymlinksInPath()
        let trashItem = resolvedHome.appendingPathComponent(".Trash/item.bin")
        try Data(repeating: 0x11, count: 1024).write(to: trashItem)

        final class ModeRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var trashed: [String] = []
            var removed: [String] = []
            func recordTrash(_ path: String) { lock.withLock { trashed.append(path) } }
            func recordRemove(_ path: String) { lock.withLock { removed.append(path) } }
            func snapshot() -> (trashed: [String], removed: [String]) { lock.withLock { (trashed, removed) } }
        }

        let recorder = ModeRecorder()
        let symlinkLink = rawRoot.appendingPathComponent("HomeLink")
        try fm.createSymbolicLink(at: symlinkLink, withDestinationURL: resolvedHome)
        let trashExec = StorageCleanupExecutor(
            homePath: symlinkLink.path,
            trashItem: { recorder.recordTrash($0.path) },
            removeItem: { recorder.recordRemove($0.path) },
            runningAppsProvider: { [] }
        )
        let trashSingleOutcome = trashExec.deleteSingle(
            path: trashItem.path, name: "item.bin", size: 1024, mode: .moveToTrash)
        #expect(trashSingleOutcome.deletedCount == 1)
        let modeSnap = recorder.snapshot()
        #expect(modeSnap.trashed.isEmpty)
        #expect(modeSnap.removed == [trashItem.path])

        // 3. StorageCleaner.deleteSingle 必须将 cleaning 置为 true 防止并发重入，并按路径归一化/父目录剪枝清理项。
        let cacheLeaf = resolvedHome.appendingPathComponent("Library/Caches/com.demo.nested/sub/blob.bin")
        try Data(repeating: 0x22, count: 4096).write(to: cacheLeaf)
        let secondCache = resolvedHome.appendingPathComponent("Library/Caches/com.demo.other/b.bin")
        try fm.createDirectory(at: secondCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 4096).write(to: secondCache)

        final class Gate: @unchecked Sendable {
            private let enteredSem = DispatchSemaphore(value: 0)
            private let releaseSem = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var callCount = 0

            func enterAndWait() {
                lock.withLock { callCount += 1 }
                enteredSem.signal()
                _ = releaseSem.wait(timeout: .now() + .seconds(2))
            }
            func waitUntilEntered() -> Bool {
                enteredSem.wait(timeout: .now() + .seconds(2)) == .success
            }
            func release() { releaseSem.signal() }
            var calls: Int { lock.withLock { callCount } }
        }

        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var flag: Bool {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }

        let gate = Gate()
        let slowExec = StorageCleanupExecutor(
            homePath: resolvedHome.path,
            trashItem: { _ in gate.enterAndWait() },
            removeItem: { _ in gate.enterAndWait() },
            runningAppsProvider: { [] }
        )
        let fdaFlag = FlagBox()
        let center = NotificationCenter()
        let cleaner = StorageCleaner(
            home: resolvedHome,
            fullDiskAccessProvider: { fdaFlag.flag },
            executor: slowExec,
            snapshotReader: { nil },
            notificationCenter: center,
            observeAppActivation: true
        )
        cleaner.rescan()
        try await waitUntil { !cleaner.scanning && cleaner.lastScannedAt != nil }
        #expect(cleaner.categories.first { $0.id == "user-caches" }?.accessDenied == true)

        // 4. 授予完全磁盘访问权限并切回应用激活时，StorageCleaner 应自动重扫并解锁受保护分类。
        fdaFlag.flag = true
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await waitUntil {
            !cleaner.scanning && cleaner.hasFullDiskAccess
                && cleaner.categories.first { $0.id == "user-caches" }?.items.count == 2
        }
        let cacheItems = try #require(cleaner.categories.first { $0.id == "user-caches" }?.items)
        #expect(cacheItems.count == 2)

        // 5. 搜索过滤后点击分类全选/反选只应影响可见子集 onlyItemIDs，不得误勾选隐藏项。
        let firstItem = try #require(cacheItems.first { $0.name == "com.demo.nested" })
        let otherItem = try #require(cacheItems.first { $0.name == "com.demo.other" })
        cleaner.deselectAll()
        cleaner.toggleCategory(id: "user-caches", selected: true, onlyItemIDs: [firstItem.id])
        let afterPartialToggle = try #require(cleaner.categories.first { $0.id == "user-caches" }?.items)
        #expect(afterPartialToggle.first { $0.id == firstItem.id }?.selected == true)
        #expect(afterPartialToggle.first { $0.id == otherItem.id }?.selected == false)

        // 6. 删除父目录（使用软链路径），验证 cleaning 锁定与后代剪枝。
        var finished = false
        let symlinkParent = symlinkLink.appendingPathComponent("Library/Caches/com.demo.nested").path
        cleaner.deleteSingle(
            path: symlinkParent, name: "com.demo.nested", size: 4096, mode: .deletePermanently
        ) { _ in
            finished = true
        }
        #expect(cleaner.cleaning)
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        #expect(entered)
        // 删除进行中时第二次 deleteSingle 应被拦截。
        cleaner.deleteSingle(
            path: symlinkParent, name: "com.demo.nested", size: 4096, mode: .deletePermanently)
        gate.release()
        try await waitUntil { finished && !cleaner.cleaning }
        #expect(gate.calls == 1)
        let remainingNames = cleaner.categories.first { $0.id == "user-caches" }?.items.map(\.name)
        #expect(remainingNames == ["com.demo.other"])

        // 7. 包含运行中 .app 的父目录也必须被拦下，且 DeletedPathMatcher 兼容父目录/软链匹配。
        #expect(
            !StorageDeleteGuard.validateDeletion(
                path: "/Users/demo/Tools",
                homePath: fakeHome.path,
                runningAppPaths: ["/Users/demo/Tools/RunningDemo.app"]
            ).isAllowed)
        let matcher = DeletedPathMatcher(paths: [symlinkParent])
        #expect(matcher.matches(cacheLeaf.path))
        #expect(!matcher.matches(secondCache.path))
    }

    @Test func deleteGuardValidationContextAndProcessRowExtraction() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("mactask-ctx-\(UUID().uuidString)")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let fakeApp = tempRoot.appendingPathComponent("Dummy.app")
        try fm.createDirectory(
            at: fakeApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data().write(to: fakeApp.appendingPathComponent("Contents/Info.plist"))

        let rows = [
            ProcessRow(
                id: ProcessID(pid: 101, start: 1), name: "Safari", cpu: 1, memory: 1024,
                executablePath: "/Applications/Safari.app/Contents/MacOS/Safari"),
            ProcessRow(
                id: ProcessID(pid: 102, start: 2), name: "Helper", cpu: 0, memory: 512,
                executablePath:
                    "/Applications/Outer.app/Contents/Helpers/Inner.app/Contents/MacOS/Inner"),
            ProcessRow(
                id: ProcessID(pid: 103, start: 3), name: "zsh", cpu: 0, memory: 256,
                executablePath: "/bin/zsh"),
            ProcessRow(
                id: ProcessID(pid: 104, start: 4), name: "unknown", cpu: nil, memory: nil,
                executablePath: nil),
            ProcessRow(
                id: ProcessID(pid: 105, start: 5), name: "appstore", cpu: 0, memory: 128,
                executablePath: "/Applications/My.appstore/bin/tool"),
            ProcessRow(
                id: ProcessID(pid: 106, start: 6), name: "upper", cpu: 0, memory: 128,
                executablePath: "/Applications/Upper.APP/Contents/MacOS/Upper"),
        ]

        let extracted = StorageDeleteGuard.runningAppBundlePaths(from: rows)
        #expect(extracted.contains("/Applications/Safari.app"))
        #expect(extracted.contains("/Applications/Outer.app"))
        #expect(extracted.contains("/Applications/Outer.app/Contents/Helpers/Inner.app"))
        #expect(extracted.contains("/Applications/Upper.APP"))
        #expect(!extracted.contains("/bin/zsh"))
        #expect(!extracted.contains("/Applications/My.appstore"))
        #expect(extracted.count == 4)

        // 验证 normalize 快速路径与边界路径完全等价。
        #expect(StorageDeleteGuard.normalize("/") == "/")
        #expect(StorageDeleteGuard.normalize("/Applications/Safari.app") == "/Applications/Safari.app")
        #expect(StorageDeleteGuard.normalize("/Applications/Safari.app/") == "/Applications/Safari.app")
        #expect(StorageDeleteGuard.normalize("/Applications//Safari.app") == "/Applications/Safari.app")
        #expect(StorageDeleteGuard.normalize("/a/b/../c/./d") == "/a/c/d")
        #expect(StorageDeleteGuard.normalize("  /tmp/中文路径  ") == "/tmp/中文路径")
        #expect(StorageDeleteGuard.normalize("/Users/demo/.Trash/a.bin") == "/Users/demo/.Trash/a.bin")

        let fakeHome = tempRoot.appendingPathComponent("Home")
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        for resolveSymlinks in [true, false] {
            let context = StorageDeleteGuard.ValidationContext(
                homePath: fakeHome.path,
                runningAppPaths: extracted,
                resolveRunningAppSymlinks: resolveSymlinks
            )
            #expect(
                !StorageDeleteGuard.validateDeletion(path: "/Applications/Safari.app", context: context)
                    .isAllowed)
            #expect(
                !StorageDeleteGuard.validateDeletion(
                    path: "/Applications/Safari.app/Contents/Resources", context: context
                ).isAllowed)
            #expect(StorageDeleteGuard.validateDeletion(path: fakeApp.path, context: context).isAllowed)
            #expect(
                !StorageDeleteGuard.validateDeletion(
                    path: fakeHome.path + "/Library/Caches/CloudKit/item", context: context
                ).isAllowed)
            #expect(
                StorageDeleteGuard.validateDeletion(
                    path: fakeHome.path + "/Downloads/archive.dmg", context: context
                ).isAllowed)
        }
    }
}
