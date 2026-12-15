import AppKit
import Darwin
import Foundation
import Testing

@testable import MacTask

struct InsightsTests {
    @MainActor private func waitUntil(
        timeout: Duration = .seconds(5), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    @MainActor @Test func storageBreakdownScanPackagesDrillDownAndPermissions() async throws {
        // APFS breakdown arithmetic and live volume lookup.
        let breakdown = DiskBreakdown(total: 1000, strictFree: 200, importantAvailable: 350)
        #expect(breakdown.purgeable == 150)
        #expect(breakdown.actualUsed == 650)
        #expect(breakdown.allocatedUsed == 800)
        let clamped = DiskBreakdown(total: 100, strictFree: 120, importantAvailable: 100)
        #expect(clamped.purgeable == 0)
        #expect(clamped.actualUsed == 0)
        #expect(clamped.allocatedUsed == 0)
        #expect(DiskBreakdown.read() != nil)
        #expect(DiskBreakdown.read(volumeURL: URL(fileURLWithPath: "/nonexistent-volume-mactask")) == nil)

        // Helpers: default specs, short paths, permission error detection.
        #expect(StorageCategorySpec.defaultSpecs().count == 7)
        #expect(StorageScanEngine.shortDisplayPath("/Users/demo", homePath: "/Users/demo") == "~")
        #expect(
            StorageScanEngine.shortDisplayPath("/Users/demo/Downloads", homePath: "/Users/demo") == "~/Downloads")
        #expect(StorageScanEngine.shortDisplayPath("/Applications", homePath: "/Users/demo") == "/Applications")
        #expect(
            StorageScanEngine.isPermissionError(
                NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        #expect(StorageScanEngine.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        #expect(!StorageScanEngine.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))

        // Build a real temporary workspace with files, nested folder, .app package, symlink, and unreadable dir.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mactask-storage-test-\(UUID().uuidString)")
        let appsDir = root.appendingPathComponent("Apps")
        let appPkg = appsDir.appendingPathComponent("Demo.app/Contents/MacOS")
        let docsDir = root.appendingPathComponent("Docs")
        let nestedDir = docsDir.appendingPathComponent("Nested/Deep")
        let deniedDir = root.appendingPathComponent("Denied")

        try fm.createDirectory(at: appPkg, withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedDir.path)
            try? fm.removeItem(at: root)
        }

        let pkgBinary = appPkg.appendingPathComponent("Demo")
        try Data(repeating: 0xAA, count: 90_000).write(to: pkgBinary)
        let bigFile = nestedDir.appendingPathComponent("archive.bin")
        try Data(repeating: 0xBB, count: 120_000).write(to: bigFile)
        let smallFile = docsDir.appendingPathComponent("notes.txt")
        try Data(repeating: 0xCC, count: 4_096).write(to: smallFile)
        // Symlink pointing to bigFile must not double-count storage.
        let symlink = docsDir.appendingPathComponent("link.bin")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: bigFile)
        // Unreadable folder triggers graceful accessDenied flag.
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)

        let specs: [StorageCategorySpec] = [
            StorageCategorySpec(
                id: "apps", name: "测试应用", subtitle: "Apps", symbol: "app.fill", accentHex: 0x2574F4,
                roots: [appsDir]),
            StorageCategorySpec(
                id: "docs", name: "测试文稿", subtitle: "Docs", symbol: "doc.fill", accentHex: 0x0E9F8F,
                roots: [docsDir]),
            StorageCategorySpec(
                id: "denied", name: "受限目录", subtitle: "Denied", symbol: "lock.fill", accentHex: 0xE5900B,
                roots: [deniedDir]),
        ]

        let syntheticTotal: UInt64 = 10_000_000
        // Silent Full Disk Access probe works via POSIX open without triggering TCC dialogs.
        #expect(FullDiskAccess.probe(paths: [smallFile.path]))
        #expect(!FullDiskAccess.probe(paths: ["/nonexistent-tcc-probe-mactask"]))
        #expect(FullDiskAccess.defaultProbePaths.count == 3)

        // When FDA is not granted, protected categories are skipped without touching disk,
        // and granting FDA + app activation triggers automatic full rescan.
        final class AccessFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func get() -> Bool { lock.withLock { value } }
            func set(_ next: Bool) { lock.withLock { value = next } }
        }
        let fdaFlag = AccessFlag()
        let activationCenter = NotificationCenter()
        let gatedSpecs: [StorageCategorySpec] = [
            StorageCategorySpec(
                id: "apps", name: "测试应用", subtitle: "Apps", symbol: "app.fill", accentHex: 0x2574F4,
                roots: [appsDir], requiresFullDiskAccess: false),
            StorageCategorySpec(
                id: "docs", name: "测试文稿", subtitle: "Docs", symbol: "doc.fill", accentHex: 0x0E9F8F,
                roots: [docsDir], requiresFullDiskAccess: true),
        ]
        do {
            let gated = StorageAnalyzer(
                specs: gatedSpecs,
                breakdownProvider: {
                    DiskBreakdown(total: syntheticTotal, strictFree: 2_000_000, importantAvailable: 3_000_000)
                },
                fullDiskAccessProvider: { fdaFlag.get() },
                largeFileThreshold: 50_000,
                notificationCenter: activationCenter,
                observeAppActivation: true
            )
            #expect(!gated.hasFullDiskAccess)
            gated.ensureScanned()
            try await waitUntil { !gated.scanning && gated.lastScannedAt != nil }
            let skippedDocs = try #require(gated.categories.first { $0.id == "docs" })
            #expect(skippedDocs.accessDenied && skippedDocs.size == 0)
            #expect(!gated.largeFiles.contains { $0.name == "archive.bin" })

            fdaFlag.set(true)
            activationCenter.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            try await waitUntil {
                gated.hasFullDiskAccess && !gated.scanning
                    && gated.largeFiles.contains { $0.name == "archive.bin" }
            }
            let scannedDocs = try #require(gated.categories.first { $0.id == "docs" })
            #expect(!scannedDocs.accessDenied && scannedDocs.size >= 120_000)
        }
        activationCenter.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        let analyzer = StorageAnalyzer(
            specs: specs,
            breakdownProvider: {
                DiskBreakdown(total: syntheticTotal, strictFree: 2_000_000, importantAvailable: 3_000_000)
            },
            fullDiskAccessProvider: { true },
            largeFileThreshold: 50_000,
            observeAppActivation: false
        )

        analyzer.ensureScanned()
        try await waitUntil { !analyzer.scanning && analyzer.lastScannedAt != nil }

        // Categories include synthetic "系统及其他数据" so total reconciles with actualUsed (7_000_000).
        #expect(analyzer.categories.contains { $0.id == "system-other" })
        let docsEntry = try #require(analyzer.categories.first { $0.id == "docs" })
        let appsEntry = try #require(analyzer.categories.first { $0.id == "apps" })
        let deniedEntry = try #require(analyzer.categories.first { $0.id == "denied" })
        #expect(docsEntry.size >= 120_000 && docsEntry.size < 220_000)
        #expect(appsEntry.size >= 90_000)
        #expect(deniedEntry.accessDenied)
        #expect(!deniedEntry.canDrillDown)
        #expect(docsEntry.matches("文稿"))
        #expect(!docsEntry.matches("不存在关键词"))

        // Large files capture both the big file and the .app package as a single unit (never internal binary).
        #expect(analyzer.largeFiles.contains { $0.name == "archive.bin" && !$0.isPackage })
        #expect(analyzer.largeFiles.contains { $0.name == "Demo.app" && $0.isPackage })
        #expect(!analyzer.largeFiles.contains { $0.name == "Demo" })

        // Drill down through cached 1st-level children and on-demand deeper folder.
        analyzer.drillInto(docsEntry)
        #expect(analyzer.breadcrumbs.count == 1)
        let nestedEntry = try #require(analyzer.currentItems.first { $0.name == "Nested" })
        #expect(nestedEntry.canDrillDown)
        analyzer.drillInto(nestedEntry)
        try await waitUntil { analyzer.breadcrumbs.count == 2 && !analyzer.loadingSubfolder }
        #expect(analyzer.currentItems.contains { $0.name == "Deep" })

        analyzer.popToBreadcrumb(id: docsEntry.id)
        #expect(analyzer.breadcrumbs.count == 1)
        analyzer.popToRoot()
        #expect(analyzer.breadcrumbs.isEmpty)

        // Record large items maintains bounded Top-N ordering.
        var capped: [StorageEntry] = []
        for idx in 1...105 {
            StorageScanEngine.recordLargeItem(
                StorageEntry(
                    id: "item-\(idx)", name: "f\(idx)", subtitle: "~", path: nil, size: UInt64(idx * 1000),
                    isDirectory: false, isPackage: false, modifiedAt: nil, categoryName: "test",
                    symbol: "doc.fill", accentHex: 0x0, accessDenied: false, children: []),
                into: &capped
            )
        }
        #expect(capped.count == StorageScanEngine.maxLargeItems)
        #expect(capped.first?.size == 105_000)
        #expect(capped.last?.size == 6_000)

        analyzer.cancelScan()
        #expect(!analyzer.scanning)
    }

    @MainActor @Test func nettopParserFrameProcessorSortingAndStreamingMonitor() async throws {
        // Scope arguments & traffic byte formatting.
        #expect(NetworkScope.external.nettopArguments.contains("external"))
        #expect(NetworkScope.external.nettopArguments.contains("undefined"))
        #expect(!NetworkScope.all.nettopArguments.contains("-t"))
        #expect(formattedTrafficBytes(0) == "0 B")
        #expect(formattedTrafficBytes(512) == "512 B")
        #expect(formattedTrafficBytes(2_560) == "2.5 KB")
        #expect(formattedTrafficBytes(12_582_912) == "12.0 MB")
        #expect(formattedTrafficBytes(2_147_483_648) == "2.0 GB")

        // Nettop CSV parsing handles dotted names, UTF-8 names, and rejects malformed lines.
        #expect(NettopParser.isHeaderLine(",bytes_in,bytes_out,"))
        #expect(!NettopParser.isHeaderLine("mDNSResponder.479,10,20,"))
        let dotted = try #require(NettopParser.parseDataLine("io.tailscale.ip.883,1024,2048,"))
        #expect(dotted == NettopEntry(pid: 883, rawName: "io.tailscale.ip", bytesIn: 1024, bytesOut: 2048))
        let utf8 = try #require(NettopParser.parseDataLine("企业微信 He.1766,500,600,"))
        #expect(utf8 == NettopEntry(pid: 1766, rawName: "企业微信 He", bytesIn: 500, bytesOut: 600))
        #expect(NettopParser.parseDataLine("") == nil)
        #expect(NettopParser.parseDataLine(",bytes_in,bytes_out,") == nil)
        #expect(NettopParser.parseDataLine("no-dot,10,20,") == nil)
        #expect(NettopParser.parseDataLine("bad.abc,10,20,") == nil)
        #expect(NettopParser.parseDataLine("bad.12,NaN,20,") == nil)

        // Resolve real process name for current PID and fall back on invalid PID.
        #expect(!NettopParser.resolveProcessName(pid: getpid(), fallback: "fallback").isEmpty)
        #expect(NettopParser.resolveProcessName(pid: -1, fallback: "fallback") == "fallback")

        // Frame processor treats frame 1 as warmup baseline and frame 2+ as real rates & session totals.
        var processor = NettopFrameProcessor()
        let known: [Int32: (id: ProcessID, name: String)] = [
            100: (ProcessID(pid: 100, start: 1), "Google Chrome")
        ]
        let frame1 = processor.consumeFrame(
            [
                NettopEntry(pid: 100, rawName: "Google Chro", bytesIn: 999_999_999, bytesOut: 888_888_888),
                NettopEntry(pid: 200, rawName: "curl", bytesIn: 100_000, bytesOut: 50_000),
            ],
            uptime: 10.0,
            knownProcesses: known,
            nameResolver: { _, fallback in fallback }
        )
        #expect(frame1.allSatisfy { $0.totalRate == 0 && $0.sessionTotal == 0 })
        #expect(frame1.first { $0.pid == 100 }?.name == "Google Chrome")

        let frame2 = processor.consumeFrame(
            [
                NettopEntry(pid: 100, rawName: "Google Chro", bytesIn: 4_000, bytesOut: 2_000),
                NettopEntry(pid: 200, rawName: "curl", bytesIn: 20_000, bytesOut: 1_000),
            ],
            uptime: 12.0,
            knownProcesses: known,
            nameResolver: { _, fallback in fallback }
        )
        let chrome = try #require(frame2.first { $0.pid == 100 })
        let curl = try #require(frame2.first { $0.pid == 200 })
        #expect(chrome.downloadRate == 2_000)
        #expect(chrome.uploadRate == 1_000)
        #expect(chrome.sessionTotal == 6_000)
        #expect(curl.downloadRate == 10_000)
        #expect(curl.totalRate == 10_500)

        // NetworkOrder sorting across every column and toggle behavior.
        var order = NetworkOrder()
        #expect(order.precedes(curl, chrome))
        order.toggle(.total)
        #expect(order.ascending)
        #expect(order.precedes(chrome, curl))
        order.toggle(.download)
        #expect(!order.ascending && order.precedes(curl, chrome))
        order.toggle(.upload)
        #expect(order.precedes(chrome, curl))
        order.toggle(.session)
        #expect(order.precedes(curl, chrome))
        order.toggle(.name)
        #expect(order.ascending && order.precedes(curl, chrome))
        order.toggle(.pid)
        #expect(order.ascending && order.precedes(chrome, curl))
        #expect(chrome.matches("chrome"))
        #expect(chrome.matches("100"))
        #expect(!chrome.matches("safari"))

        // Virtual tunnel detection flags processes whose throughput far exceeds physical NIC speed.
        let tunLoop = ProcessNetworkRow(
            pid: 2190, processID: nil, name: "verge-mihomo",
            downloadRate: 6_000_000, uploadRate: 1_000, sessionDownload: 0, sessionUpload: 0)
        #expect(tunLoop.isLikelyVirtualTraffic(physicalTotalRate: 20_000))
        #expect(!tunLoop.isLikelyVirtualTraffic(physicalTotalRate: 5_000_000))
        #expect(!tunLoop.isLikelyVirtualTraffic(physicalTotalRate: nil))
        #expect(!chrome.isLikelyVirtualTraffic(physicalTotalRate: 0))

        // Streaming ProcessNetworkMonitor with mock factory (warmup -> rates -> scope switch -> error).
        final class MockStreamFactory: NettopLineStreamFactory, @unchecked Sendable {
            private let lock = NSLock()
            var requestedScopes: [NetworkScope] = []
            var shouldFail = false

            func streamLines(scope: NetworkScope) -> AsyncThrowingStream<String, Error> {
                let fail = lock.withLock {
                    requestedScopes.append(scope)
                    return shouldFail
                }
                return AsyncThrowingStream { continuation in
                    if fail {
                        continuation.finish(
                            throwing: NSError(
                                domain: "NettopTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "采样中断"]))
                        return
                    }
                    continuation.yield(",bytes_in,bytes_out,")
                    continuation.yield("AppA.10,900000,100000,")
                    continuation.yield(",bytes_in,bytes_out,")
                    continuation.yield("AppA.10,4096,2048,")
                    continuation.yield("AppB.20,16384,0,")
                    continuation.finish()
                }
            }
        }

        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            private var now: TimeInterval = 100
            func tick() -> TimeInterval {
                lock.withLock {
                    now += 2
                    return now
                }
            }
        }
        let factory = MockStreamFactory()
        let clock = FakeClock()
        let termCenter = NotificationCenter()
        let netMonitor = ProcessNetworkMonitor(
            streamFactory: factory,
            knownProcessesProvider: { [10: (ProcessID(pid: 10, start: 1), "Full App A")] },
            uptimeProvider: { clock.tick() },
            flushDelay: .milliseconds(20),
            notificationCenter: termCenter
        )

        netMonitor.start()
        try await waitUntil { !netMonitor.warmingUp && netMonitor.rows.count == 2 }
        let sorted = netMonitor.filtered(query: "")
        #expect(sorted.map(\.pid) == [20, 10])
        #expect(sorted[1].name == "Full App A")
        #expect(sorted[0].downloadRate == 8_192)
        #expect(netMonitor.filtered(query: "Full App").count == 1)

        // App termination notification stops streaming immediately.
        termCenter.post(name: NSApplication.willTerminateNotification, object: nil)
        try await waitUntil { !netMonitor.running }
        #expect(!netMonitor.running)
        netMonitor.start()
        try await waitUntil { !netMonitor.warmingUp }

        // Switching scope restarts stream with new scope.
        netMonitor.scope = .all
        try await waitUntil { factory.requestedScopes == [.external, .external, .all] && !netMonitor.warmingUp }
        #expect(factory.requestedScopes == [.external, .external, .all])

        // Error path surfaces explicit error message.
        factory.shouldFail = true
        netMonitor.restart()
        try await waitUntil { netMonitor.error != nil }
        #expect(netMonitor.error == "采样中断")
        #expect(!netMonitor.running)

        // Real /usr/bin/nettop PTY smoke test verifies instant first frame (< 2s) and 2nd delta frame (< 5s).
        let liveStart = ContinuousClock.now
        let liveStream = LiveNettopLineStreamFactory().streamLines(scope: .external)
        var headers = 0
        for try await line in liveStream {
            if NettopParser.isHeaderLine(line) {
                headers += 1
                if headers == 2 { break }
            }
        }
        let elapsed = ContinuousClock.now - liveStart
        #expect(headers == 2)
        #expect(elapsed < .seconds(6))
    }

    @MainActor @Test func monitorLocatePIDSwitchesBackToProcessTab() {
        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        var snapshot = Snapshot()
        let target = ProcessRow(id: ProcessID(pid: 4242, start: 99), name: "TestApp", cpu: 12.5, memory: 100_000)
        snapshot.rows = [target]
        monitor.apply(snapshot)

        monitor.selectSection(.memory)
        #expect(monitor.section == .memory && monitor.order.column == .memory)
        monitor.selectSection(.storage)
        #expect(monitor.section == .storage)
        monitor.selectSection(.network)
        #expect(monitor.section == .network)
        #expect(DashboardSection.allCases.allSatisfy { !$0.symbol.isEmpty })

        monitor.locate(pid: 4242)
        #expect(monitor.section == .cpu)
        #expect(monitor.selection == target.id)
        #expect(monitor.reveal == target.id)

        monitor.locate(pid: 99999)
        #expect(monitor.notice == "该进程已退出")
    }

    @MainActor @Test func processAndStorageInspectorReadLiveDetailsAndFormatHelpers() throws {
        // Duration formatting across seconds, minutes, hours, and days.
        #expect(InspectorFormat.duration(-5) == "0 秒")
        #expect(InspectorFormat.duration(42) == "42 秒")
        #expect(InspectorFormat.duration(125) == "2 分 5 秒")
        #expect(InspectorFormat.duration(7_380) == "2 小时 3 分")
        #expect(InspectorFormat.duration(90_000) == "1 天 1 小时")

        // App bundle path extraction for Finder reveal.
        #expect(
            InspectorFormat.revealPath(from: "/Applications/WeChat.app/Contents/MacOS/WeChat")
                == "/Applications/WeChat.app")
        #expect(InspectorFormat.revealPath(from: "/usr/bin/python3") == "/usr/bin/python3")

        // KERN_PROCARGS2 binary parser handles normal args, truncation, and malformed payloads.
        var payload = Data()
        var argc: Int32 = 3
        withUnsafeBytes(of: &argc) { payload.append(contentsOf: $0) }
        payload.append(contentsOf: "/usr/bin/demo\0\0\0".utf8)
        payload.append(contentsOf: "/usr/bin/demo\0--flag\0value\0".utf8)
        #expect(InspectorFormat.parseProcArgs2(payload) == "/usr/bin/demo --flag value")
        #expect(InspectorFormat.parseProcArgs2(payload, maxCharacters: 12) == "/usr/bin/dem…")
        #expect(InspectorFormat.parseProcArgs2(Data([0, 1])) == nil)
        var zeroArgc: Int32 = 0
        let zeroData = withUnsafeBytes(of: &zeroArgc) { Data($0) } + Data([0, 0, 0, 0])
        #expect(InspectorFormat.parseProcArgs2(zeroData) == nil)
        #expect(InspectorFormat.machTicksToSeconds(1_000_000) > 0)

        // Live inspection of current test process succeeds with rich metadata.
        let current = ProcessInspector.inspect(pid: getpid(), fallbackName: "MacTaskTests")
        #expect(current.pid == getpid())
        #expect(!current.permissionLimited)
        #expect(current.executablePath != nil)
        #expect(current.parentPID != nil)
        #expect(current.userName != nil)
        #expect(current.startedAt != nil)
        #expect((current.threadCount ?? 0) >= 1)
        #expect(current.cpuTimeSeconds != nil)
        #expect(current.diskReadBytes != nil)
        #expect(current.commandLine != nil)
        _ = ProcessInspector.detectArchitecture(pid: getpid())

        // Invalid PID degrades cleanly without throwing.
        let missing = ProcessInspector.inspect(pid: -1, fallbackName: "Missing")
        #expect(missing.permissionLimited)
        #expect(missing.executablePath == nil)
        #expect(missing.commandLine == nil)

        // StorageInspector reads creation/modification dates and direct child count.
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("mactask-inspector-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let sampleFile = tempDir.appendingPathComponent("sample.dat")
        try Data(repeating: 1, count: 1024).write(to: sampleFile)

        let dirEntry = StorageEntry(
            id: tempDir.path, name: "Temp", subtitle: tempDir.path, path: tempDir.path, size: 1024,
            isDirectory: true, isPackage: false, modifiedAt: nil, categoryName: "测试",
            symbol: "folder.fill", accentHex: 0x0E9F8F, accessDenied: false, children: [])
        let dirDetail = StorageInspector.inspect(dirEntry)
        #expect(dirDetail.directChildCount == 1)
        #expect(dirDetail.createdAt != nil)
        #expect(dirDetail.modifiedAt != nil)

        let fileEntry = StorageEntry(
            id: sampleFile.path, name: "sample.dat", subtitle: tempDir.path, path: sampleFile.path, size: 1024,
            isDirectory: false, isPackage: false, modifiedAt: nil, categoryName: "测试",
            symbol: "doc.fill", accentHex: 0x0E9F8F, accessDenied: false, children: [])
        let fileDetail = StorageInspector.inspect(fileEntry)
        #expect(fileDetail.directChildCount == nil)
        #expect(fileDetail.modifiedAt != nil)

        let syntheticEntry = StorageEntry(
            id: "other", name: "系统及其他", subtitle: "汇总", path: nil, size: 500,
            isDirectory: false, isPackage: false, modifiedAt: nil, categoryName: "系统",
            symbol: "gearshape.2.fill", accentHex: 0x64748B, accessDenied: false, children: [])
        let syntheticDetail = StorageInspector.inspect(syntheticEntry)
        #expect(syntheticDetail.directChildCount == nil)
        #expect(syntheticDetail.createdAt == nil)
    }
}
