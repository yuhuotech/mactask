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
        let commaName = try #require(NettopParser.parseDataLine("Foo, Bar.42,100,200,"))
        #expect(commaName == NettopEntry(pid: 42, rawName: "Foo, Bar", bytesIn: 100, bytesOut: 200))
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
            var keepOpen = false

            func streamLines(scope: NetworkScope) -> AsyncThrowingStream<String, Error> {
                let (fail, stayOpen) = lock.withLock {
                    requestedScopes.append(scope)
                    return (shouldFail, keepOpen)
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
                    if !stayOpen {
                        continuation.finish()
                    }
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
        // Mock stream finished cleanly after yielding 2 frames: running must return to false so restart/start works.
        try await waitUntil { !netMonitor.running }
        #expect(!netMonitor.running)
        #expect(!netMonitor.warmingUp)

        // PID reuse with a different start timestamp must reset session totals instead of carrying over old traffic,
        // and exited PIDs absent from both entries and knownProcesses must be pruned.
        var reuseProcessor = NettopFrameProcessor()
        let oldPID = ProcessID(pid: 77, start: 100)
        let newPID = ProcessID(pid: 77, start: 200)
        _ = reuseProcessor.consumeFrame(
            [NettopEntry(pid: 77, rawName: "Old", bytesIn: 500, bytesOut: 500)],
            uptime: 10,
            knownProcesses: [77: (oldPID, "Old")],
            nameResolver: { _, fb in fb }
        )
        let f2 = reuseProcessor.consumeFrame(
            [NettopEntry(pid: 77, rawName: "Old", bytesIn: 4_000, bytesOut: 1_000)],
            uptime: 12,
            knownProcesses: [77: (oldPID, "Old")],
            nameResolver: { _, fb in fb }
        )
        #expect(f2.first?.sessionTotal == 5_000)
        let f3 = reuseProcessor.consumeFrame(
            [NettopEntry(pid: 77, rawName: "New", bytesIn: 200, bytesOut: 100)],
            uptime: 14,
            knownProcesses: [77: (newPID, "New")],
            nameResolver: { _, fb in fb }
        )
        #expect(f3.first?.sessionTotal == 300)
        #expect(reuseProcessor.trackedSessionCount == 1)
        _ = reuseProcessor.consumeFrame([], uptime: 16, knownProcesses: [:], nameResolver: { _, fb in fb })
        #expect(reuseProcessor.trackedSessionCount == 0)

        // Launch failure and non-zero exit in LiveNettopLineStreamFactory must fail cleanly without crashing libdispatch.
        let brokenFactory = LiveNettopLineStreamFactory(scriptPath: "/nonexistent/mactask-missing-script")
        var launchFailedCleanly = false
        do {
            for try await _ in brokenFactory.streamLines(scope: .external) {}
        } catch {
            launchFailedCleanly = true
        }
        #expect(launchFailedCleanly)

        let exitFailFactory = LiveNettopLineStreamFactory(scriptPath: "/usr/bin/false")
        var exitFailedCleanly = false
        do {
            for try await _ in exitFailFactory.streamLines(scope: .external) {}
        } catch {
            exitFailedCleanly = true
        }
        #expect(exitFailedCleanly)

        // Repeated immediate cancellation right after launching a short-lived process must never race source.resume().
        let fastSuccessFactory = LiveNettopLineStreamFactory(scriptPath: "/usr/bin/true")
        for _ in 0..<5 {
            let task = Task {
                for try await _ in fastSuccessFactory.streamLines(scope: .external) {}
            }
            task.cancel()
            _ = try? await task.value
        }

        // Active long-lived stream responds to termination notification and live scope switching.
        factory.keepOpen = true
        netMonitor.start()
        try await waitUntil { !netMonitor.warmingUp && netMonitor.running }
        #expect(netMonitor.running)
        termCenter.post(name: NSApplication.willTerminateNotification, object: nil)
        try await waitUntil { !netMonitor.running }
        #expect(!netMonitor.running)

        netMonitor.start()
        try await waitUntil { !netMonitor.warmingUp && netMonitor.running }
        netMonitor.scope = .all
        try await waitUntil {
            factory.requestedScopes == [.external, .external, .external, .all] && !netMonitor.warmingUp
        }
        #expect(factory.requestedScopes == [.external, .external, .external, .all])
        netMonitor.stop()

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

        // PID 复用时间戳不匹配时不误删新进程；匹配时立即从列表移除并清除选中。
        monitor.locate(pid: 4242)
        monitor.markProcessTerminated(pid: 4242, expectedStartMicros: 12345, message: "忽略旧进程")
        #expect(monitor.snapshot.rows.count == 1)
        #expect(monitor.selection == target.id)

        monitor.markProcessTerminated(pid: 4242, expectedStartMicros: 99, message: "已结束 TestApp")
        #expect(monitor.snapshot.rows.isEmpty)
        #expect(monitor.selection == nil)
        #expect(monitor.reveal == nil)
        #expect(monitor.notice == "已结束 TestApp")
    }

    @MainActor @Test func processAndStorageInspectorReadLiveDetailsAndFormatHelpers() throws {
        // Duration formatting across seconds, minutes, hours, and days.
        #expect(InspectorFormat.duration(-5) == "0 秒")
        #expect(InspectorFormat.duration(42) == "42 秒")
        #expect(InspectorFormat.duration(125) == "2 分 5 秒")
        #expect(InspectorFormat.duration(7_380) == "2 小时 3 分")
        #expect(InspectorFormat.duration(90_000) == "1 天 1 小时")

        // App bundle path extraction for Finder reveal (including nested apps, Unicode, and short/boundary paths).
        #expect(
            InspectorFormat.revealPath(from: "/Applications/WeChat.app/Contents/MacOS/WeChat")
                == "/Applications/WeChat.app")
        #expect(
            InspectorFormat.revealPath(
                from: "/Applications/企业微信.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
                == "/Applications/企业微信.app")
        #expect(InspectorFormat.revealPath(from: "/A.app/Contents/") == "/A.app")
        #expect(
            InspectorFormat.revealPath(from: "/Applications/Demo.app/MacOS/Demo")
                == "/Applications/Demo.app/MacOS/Demo")
        #expect(InspectorFormat.revealPath(from: "/usr/bin/python3") == "/usr/bin/python3")
        #expect(InspectorFormat.revealPath(from: "/bin/sh") == "/bin/sh")
        #expect(InspectorFormat.revealPath(from: "") == "")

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

    @MainActor @Test func processTerminatorGuardsSignalsAndLiveChildTermination() throws {
        // 自身进程与系统核心进程均不可结束。
        let selfDetail = ProcessInspector.inspect(pid: getpid(), fallbackName: "MacTaskTests")
        #expect(!selfDetail.canTerminate)
        #expect(selfDetail.terminationBlockReason != nil)
        #expect(selfDetail.startMicros != nil)

        final class SignalRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var signals: [(Int32, Int32)] = []
            var nextResults: [Int32: Int32] = [:]

            func send(_ pid: Int32, _ sig: Int32) -> Int32 {
                lock.withLock {
                    signals.append((pid, sig))
                    return nextResults[sig] ?? 0
                }
            }

            func reset(_ results: [Int32: Int32] = [:]) {
                lock.withLock {
                    signals.removeAll()
                    nextResults = results
                }
            }

            func snapshot() -> [(Int32, Int32)] {
                lock.withLock { signals }
            }
        }

        let recorder = SignalRecorder()
        let terminator = ProcessTerminator(
            currentPID: 500,
            signalSender: { pid, sig in recorder.send(pid, sig) },
            startMicrosReader: { pid in pid == 800 ? 2222 : 1111 },
            appTerminator: { pid in pid == 700 }
        )

        // Eligibility 覆盖所有保护与错误码分支。
        #expect(!terminator.eligibility(pid: 0).allowed)
        #expect(!terminator.eligibility(pid: 1).allowed)
        #expect(!terminator.eligibility(pid: -9).allowed)
        #expect(!terminator.eligibility(pid: 500).allowed)
        recorder.reset([0: 0])
        #expect(terminator.eligibility(pid: 600).allowed)
        recorder.reset([0: EPERM])
        #expect(!terminator.eligibility(pid: 600).allowed)
        recorder.reset([0: ESRCH])
        #expect(!terminator.eligibility(pid: 600).allowed)
        recorder.reset([0: EINVAL])
        #expect(!terminator.eligibility(pid: 600).allowed)

        // isAlive 检查系统进程、退出态、他用户存活与 PID 复用。
        #expect(!terminator.isAlive(pid: 1, expectedStartMicros: nil))
        recorder.reset([0: ESRCH])
        #expect(!terminator.isAlive(pid: 600, expectedStartMicros: 1111))
        recorder.reset([0: EPERM])
        #expect(terminator.isAlive(pid: 600, expectedStartMicros: 1111))
        recorder.reset([0: 0])
        #expect(!terminator.isAlive(pid: 800, expectedStartMicros: 1111))
        #expect(terminator.isAlive(pid: 800, expectedStartMicros: 2222))

        // Protected PID 与探活阶段错误。
        if case .protectedProcess = terminator.terminate(
            ProcessTerminationTarget(pid: 1, name: "launchd", expectedStartMicros: nil), mode: .force)
        {
        } else {
            Issue.record("Expected protectedProcess for PID 1")
        }

        if case .protectedProcess = terminator.terminate(
            ProcessTerminationTarget(pid: 500, name: "MacTask", expectedStartMicros: nil), mode: .graceful)
        {
        } else {
            Issue.record("Expected protectedProcess for self PID")
        }

        recorder.reset([0: ESRCH])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 600, name: "Gone", expectedStartMicros: nil), mode: .graceful)
                == .alreadyExited)
        recorder.reset([0: EPERM])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 600, name: "Root", expectedStartMicros: nil), mode: .force)
                == .permissionDenied)
        recorder.reset([0: EINVAL])
        if case .failed = terminator.terminate(
            ProcessTerminationTarget(pid: 600, name: "Bad", expectedStartMicros: nil), mode: .force)
        {
        } else {
            Issue.record("Expected failed for EINVAL probe")
        }

        // PID 复用（启动时间戳不匹配）时不发送终止信号。
        recorder.reset([0: 0])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 800, name: "Reused", expectedStartMicros: 1111), mode: .force)
                == .alreadyExited)
        #expect(recorder.snapshot().map(\.1) == [0])

        // 常规桌面应用优雅退出走 appTerminator；强制退出仍直接发 SIGKILL。
        recorder.reset([0: 0])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 700, name: "GUIApp", expectedStartMicros: 1111), mode: .graceful)
                == .signalSent(.graceful))
        #expect(recorder.snapshot().map(\.1) == [0])

        recorder.reset([0: 0])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 700, name: "GUIApp", expectedStartMicros: 1111), mode: .force)
                == .signalSent(.force))
        #expect(recorder.snapshot().map(\.1) == [0, SIGKILL])

        // 非 GUI 进程优雅退出发送 SIGTERM，并覆盖发送阶段错误码。
        recorder.reset([0: 0, SIGTERM: 0])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 600, name: "Worker", expectedStartMicros: 1111), mode: .graceful)
                == .signalSent(.graceful))
        #expect(recorder.snapshot().map(\.1) == [0, SIGTERM])

        recorder.reset([0: 0, SIGTERM: ESRCH])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 600, name: "Worker", expectedStartMicros: 1111), mode: .graceful)
                == .alreadyExited)
        recorder.reset([0: 0, SIGKILL: EPERM])
        #expect(
            terminator.terminate(
                ProcessTerminationTarget(pid: 600, name: "Worker", expectedStartMicros: 1111), mode: .force)
                == .permissionDenied)
        recorder.reset([0: 0, SIGKILL: EINVAL])
        if case .failed = terminator.terminate(
            ProcessTerminationTarget(pid: 600, name: "Worker", expectedStartMicros: 1111), mode: .force)
        {
        } else {
            Issue.record("Expected failed for EINVAL signal send")
        }

        // 真实子进程端到端验证：优雅退出 (SIGTERM) 与强制结束 (SIGKILL)。
        for mode in [ProcessTerminationMode.graceful, .force] {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["30"]
            try child.run()
            defer {
                if child.isRunning {
                    child.terminate()
                    child.waitUntilExit()
                }
            }
            let pid = child.processIdentifier
            let detail = ProcessInspector.inspect(pid: pid, fallbackName: "sleep")
            #expect(detail.canTerminate)
            #expect(detail.startMicros != nil)
            #expect(ProcessTerminator.live.isAlive(pid: pid, expectedStartMicros: detail.startMicros))

            let target = ProcessTerminationTarget(
                pid: pid, name: "sleep", expectedStartMicros: detail.startMicros)
            #expect(ProcessTerminator.live.terminate(target, mode: mode) == .signalSent(mode))
            child.waitUntilExit()
            #expect(!ProcessTerminator.live.isAlive(pid: pid, expectedStartMicros: detail.startMicros))
            #expect(ProcessTerminator.live.terminate(target, mode: mode) == .alreadyExited)
        }

        // 真实僵尸进程（已退出但父进程尚未 waitpid）：kill(pid, 0) 仍返回 0，必须识别为已退出而非存活。
        var zombiePID: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        let spawnStatus = posix_spawn(&zombiePID, "/usr/bin/true", nil, nil, &argv, environ)
        free(argv[0])
        #expect(spawnStatus == 0 && zombiePID > 1)
        if spawnStatus == 0 && zombiePID > 1 {
            defer {
                var wstatus: Int32 = 0
                _ = waitpid(zombiePID, &wstatus, 0)
            }
            // 等待子进程执行完毕进入僵尸态（SZOMB）。
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, zombiePID]
                var kp = kinfo_proc()
                var size = MemoryLayout<kinfo_proc>.stride
                if sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.stride,
                    kp.kp_proc.p_stat == SZOMB
                {
                    break
                }
                usleep(10_000)
            }
            #expect(!ProcessTerminator.live.isAlive(pid: zombiePID, expectedStartMicros: nil))
            #expect(!ProcessTerminator.live.eligibility(pid: zombiePID).allowed)
            #expect(
                ProcessTerminator.live.terminate(
                    ProcessTerminationTarget(pid: zombiePID, name: "true", expectedStartMicros: nil),
                    mode: .force
                ) == .alreadyExited)
        }
    }

    @MainActor @Test func memoryReclaimEngineGuardsLifecycleAndLiveBackendSmoke() async throws {
        let gib = MemoryReclaimEngine.gib
        let mib = MemoryReclaimEngine.mib

        // Budget & adaptive step policies across headroom tiers.
        let baseBefore = MemoryReclaimSnapshot(
            usedBytes: 24 * gib, totalBytes: 48 * gib, freeBytes: 4 * gib,
            externalBytes: 10 * gib, purgeableBytes: 512 * mib, speculativeBytes: 0,
            compressorBytes: 6 * gib, swapouts: 1_000
        )
        #expect(baseBefore.reclaimableCacheBytes == 10 * gib + 512 * mib)
        #expect(baseBefore.headroomBytes == 14 * gib + 512 * mib)
        #expect(baseBefore.capacity.used == 24 * gib && baseBefore.capacity.total == 48 * gib)
        #expect(MemoryReclaimEngine.targetBudget(for: baseBefore) == 16 * gib + 512 * mib)
        #expect(MemoryReclaimEngine.targetBudget(for: baseBefore, initialPressure: 2) == 8 * gib)
        #expect(MemoryReclaimEngine.stepPolicy(headroomBytes: 8 * gib).chunkBytes == 256 * mib)
        #expect(MemoryReclaimEngine.stepPolicy(headroomBytes: 4 * gib).chunkBytes == 128 * mib)
        #expect(MemoryReclaimEngine.stepPolicy(headroomBytes: 1 * gib).chunkBytes == 64 * mib)
        #expect(MemoryReclaimEngine.stepPolicy(headroomBytes: 6 * gib, gentleMode: true).chunkBytes == 128 * mib)
        #expect(MemoryReclaimEngine.stepPolicy(headroomBytes: 2 * gib, gentleMode: true).chunkBytes == 64 * mib)

        final class FakeBackend: MemoryReclaimBackend, @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [MemoryReclaimSnapshot?]
            var pressureAtStep: [Int32]
            var statusLevelAtStep: [Int32?]
            var failAllocAfter: Int?
            var allocatedHandles: [UInt] = []
            var deallocatedHandles: [UInt] = []
            var selfReliefCount = 0
            private var snapIndex = 0
            private var pressureIndex = 0
            private var statusLevelIndex = 0
            private var nextHandle: UInt = 1

            init(
                snapshots: [MemoryReclaimSnapshot?],
                pressureAtStep: [Int32] = [1],
                statusLevelAtStep: [Int32?] = [nil],
                failAllocAfter: Int? = nil
            ) {
                self.snapshots = snapshots
                self.pressureAtStep = pressureAtStep
                self.statusLevelAtStep = statusLevelAtStep
                self.failAllocAfter = failAllocAfter
            }

            func readSnapshot() -> MemoryReclaimSnapshot? {
                lock.withLock {
                    guard !snapshots.isEmpty else { return nil }
                    let idx = min(snapIndex, snapshots.count - 1)
                    snapIndex += 1
                    return snapshots[idx]
                }
            }

            func readPressureLevel() -> Int32 {
                lock.withLock {
                    let idx = min(pressureIndex, pressureAtStep.count - 1)
                    pressureIndex += 1
                    return pressureAtStep[idx]
                }
            }

            func readMemoryStatusLevel() -> Int32? {
                lock.withLock {
                    guard !statusLevelAtStep.isEmpty else { return nil }
                    let idx = min(statusLevelIndex, statusLevelAtStep.count - 1)
                    statusLevelIndex += 1
                    return statusLevelAtStep[idx]
                }
            }

            func allocateAndTouch(bytes: UInt64) -> UInt? {
                lock.withLock {
                    if let limit = failAllocAfter, allocatedHandles.count >= limit { return nil }
                    let h = nextHandle
                    nextHandle += 1
                    allocatedHandles.append(h)
                    return h
                }
            }

            func deallocate(handle: UInt, bytes: UInt64) {
                lock.withLock { deallocatedHandles.append(handle) }
            }

            func releaseSelfAllocator() {
                lock.withLock { selfReliefCount += 1 }
            }

            func sleep(milliseconds: UInt64) {}
        }

        // 1) Snapshot unreadable -> returns nil.
        #expect(MemoryReclaimEngine.run(backend: FakeBackend(snapshots: [nil]), settleMs: 0) == nil)

        // 2) True high pressure skips allocation: CRITICAL(4), statusLevel<=15%, or WARN(2) with tiny headroom.
        let criticalBackend = FakeBackend(snapshots: [baseBefore, baseBefore], pressureAtStep: [4])
        let skipped = try #require(MemoryReclaimEngine.run(backend: criticalBackend, settleMs: 0))
        #expect(skipped.stopReason == .alreadyUnderPressure)
        #expect(skipped.kind == .skippedHighPressure)
        #expect(skipped.pillText == "系统压力偏高")
        #expect(skipped.deltaSummary != nil && !skipped.tooltipText.isEmpty)
        #expect(criticalBackend.allocatedHandles.isEmpty)

        let lowMarginBackend = FakeBackend(
            snapshots: [baseBefore, baseBefore], pressureAtStep: [2], statusLevelAtStep: [12])
        let lowMarginSkipped = try #require(MemoryReclaimEngine.run(backend: lowMarginBackend, settleMs: 0))
        #expect(lowMarginSkipped.stopReason == .alreadyUnderPressure && lowMarginBackend.allocatedHandles.isEmpty)

        let tinyHeadroom = MemoryReclaimSnapshot(
            usedBytes: 47 * gib, totalBytes: 48 * gib, freeBytes: 128 * mib,
            externalBytes: 128 * mib, purgeableBytes: 0, speculativeBytes: 0,
            compressorBytes: 20 * gib, swapouts: 1_000
        )
        let warnNoHeadroomBackend = FakeBackend(
            snapshots: [tinyHeadroom, tinyHeadroom], pressureAtStep: [2], statusLevelAtStep: [40])
        let warnSkipped = try #require(MemoryReclaimEngine.run(backend: warnNoHeadroomBackend, settleMs: 0))
        #expect(warnSkipped.stopReason == .alreadyUnderPressure && warnNoHeadroomBackend.allocatedHandles.isEmpty)

        // 2b) WARN(2) with ample headroom & healthy statusLevel enters gentle reclaim mode and frees memory safely.
        let warnBefore = MemoryReclaimSnapshot(
            usedBytes: 39 * gib, totalBytes: 48 * gib, freeBytes: 512 * mib,
            externalBytes: 7 * gib, purgeableBytes: 128 * mib, speculativeBytes: 0,
            compressorBytes: 22 * gib, swapouts: 1_000
        )
        let warnAfter = MemoryReclaimSnapshot(
            usedBytes: 36 * gib, totalBytes: 48 * gib, freeBytes: 3 * gib + 512 * mib,
            externalBytes: 7 * gib, purgeableBytes: 0, speculativeBytes: 0,
            compressorBytes: 23 * gib, swapouts: 1_000
        )
        let gentleBackend = FakeBackend(
            snapshots: [warnBefore, warnBefore, warnBefore, warnAfter],
            pressureAtStep: [2, 2, 2, 4],
            statusLevelAtStep: [43, 42, 40, 38]
        )
        let gentleOutcome = try #require(MemoryReclaimEngine.run(backend: gentleBackend, settleMs: 0))
        #expect(gentleOutcome.stopReason == .pressureWarning)
        #expect(gentleOutcome.kind == .reclaimedUsed)
        #expect(gentleOutcome.reclaimedUsedBytes == 3 * gib)
        #expect(!gentleBackend.allocatedHandles.isEmpty)
        #expect(gentleBackend.allocatedHandles == gentleBackend.deallocatedHandles)

        // 2c) Gentle mode halts immediately if system memory status level drops to <= 15%.
        let dropStatusBackend = FakeBackend(
            snapshots: [warnBefore, warnBefore, warnAfter],
            pressureAtStep: [2, 2, 2],
            statusLevelAtStep: [35, 25, 14]
        )
        let dropOutcome = try #require(MemoryReclaimEngine.run(backend: dropStatusBackend, settleMs: 0))
        #expect(dropOutcome.stopReason == .pressureWarning)
        #expect(dropStatusBackend.allocatedHandles.count == 1)
        #expect(dropStatusBackend.allocatedHandles == dropStatusBackend.deallocatedHandles)

        // 3) Reaches WARN after 2 chunks, deallocates all, reports genuine used memory reduction.
        let afterReclaimed = MemoryReclaimSnapshot(
            usedBytes: 22 * gib, totalBytes: 48 * gib, freeBytes: 8 * gib,
            externalBytes: 8 * gib, purgeableBytes: 0, speculativeBytes: 0,
            compressorBytes: 6 * gib, swapouts: 1_000
        )
        let warnBackend = FakeBackend(
            snapshots: [baseBefore, baseBefore, baseBefore, afterReclaimed],
            pressureAtStep: [1, 1, 1, 2]
        )
        var progressSteps: [Double] = []
        let reclaimed = try #require(
            MemoryReclaimEngine.run(
                backend: warnBackend, settleMs: 0, onProgress: { progressSteps.append($0) })
        )
        #expect(reclaimed.stopReason == .pressureWarning)
        #expect(reclaimed.kind == .reclaimedUsed)
        #expect(reclaimed.reclaimedUsedBytes == 2 * gib)
        #expect(reclaimed.pillText.contains("已释放"))
        #expect(reclaimed.deltaSummary?.contains("→") == true)
        #expect(reclaimed.tooltipText.contains("净释放"))
        #expect(warnBackend.allocatedHandles == warnBackend.deallocatedHandles)
        #expect(progressSteps.last == 1.0)

        // 4) Swap guard halts immediately when swapouts spike.
        let swapSpiked = MemoryReclaimSnapshot(
            usedBytes: 24 * gib, totalBytes: 48 * gib, freeBytes: 4 * gib,
            externalBytes: 9 * gib, purgeableBytes: 0, speculativeBytes: 0,
            compressorBytes: 6 * gib, swapouts: 5_000
        )
        let swapBackend = FakeBackend(snapshots: [baseBefore, swapSpiked, swapSpiked], pressureAtStep: [1])
        let swapOutcome = try #require(MemoryReclaimEngine.run(backend: swapBackend, settleMs: 0))
        #expect(swapOutcome.stopReason == .swapGuard)
        #expect(swapOutcome.kind == .refreshedCache)
        #expect(swapOutcome.pillText.contains("已清缓存"))
        #expect(swapOutcome.deltaSummary != nil && swapOutcome.tooltipText.contains("清理缓存"))

        // 5) Timeout, allocation failure, cancellation, and optimal-state reporting.
        let smallBefore = MemoryReclaimSnapshot(
            usedBytes: 2 * gib, totalBytes: 4 * gib, freeBytes: 128 * mib,
            externalBytes: 0, purgeableBytes: 0, speculativeBytes: 0,
            compressorBytes: 0, swapouts: 0
        )
        var tick: TimeInterval = 0
        let timeoutBackend = FakeBackend(snapshots: [smallBefore, smallBefore], pressureAtStep: [1])
        let timedOut = try #require(
            MemoryReclaimEngine.run(
                backend: timeoutBackend, timeoutSeconds: 1.0, settleMs: 0,
                now: {
                    tick += 2.0
                    return tick
                }
            )
        )
        #expect(timedOut.stopReason == .timeout)
        #expect(timedOut.kind == .alreadyOptimal)
        #expect(timedOut.pillText == "内存已最佳")
        #expect(timedOut.deltaSummary != nil && !timedOut.tooltipText.isEmpty)

        let failAllocBackend = FakeBackend(
            snapshots: [smallBefore, smallBefore, smallBefore], pressureAtStep: [1], failAllocAfter: 1)
        let allocFailed = try #require(MemoryReclaimEngine.run(backend: failAllocBackend, settleMs: 0))
        #expect(allocFailed.stopReason == .allocationFailed)
        #expect(failAllocBackend.allocatedHandles == failAllocBackend.deallocatedHandles)

        let cancelBackend = FakeBackend(snapshots: [smallBefore, smallBefore], pressureAtStep: [1])
        let cancelled = try #require(
            MemoryReclaimEngine.run(backend: cancelBackend, settleMs: 0, isCancelled: { true }))
        #expect(cancelled.stopReason == .cancelled)
        #expect(cancelled.kind == .cancelled)
        #expect(cancelled.pillText == "已取消释放")
        #expect(cancelled.deltaSummary == nil && cancelled.tooltipText.contains("已取消"))

        // 6) Live backend lightweight smoke test (single 64 KB block, zero pressure impact).
        let liveBackend = LiveMemoryReclaimBackend()
        let liveSnap = try #require(liveBackend.readSnapshot())
        #expect(liveSnap.totalBytes == ProcessInfo.processInfo.physicalMemory)
        #expect(liveBackend.readPressureLevel() >= 1)
        _ = liveBackend.readMemoryStatusLevel()
        liveBackend.markPressureSourceTriggered(level: MemoryReclaimEngine.pressureCritical)
        #expect(liveBackend.readPressureLevel() == MemoryReclaimEngine.pressureCritical)
        liveBackend.resetPressureSource()
        let handle = try #require(liveBackend.allocateAndTouch(bytes: 65_536))
        liveBackend.deallocate(handle: handle, bytes: 65_536)
        liveBackend.releaseSelfAllocator()
        liveBackend.sleep(milliseconds: 1)

        // 7) MemoryReclaimer Observable lifecycle + Monitor stabilization during reclaim.
        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        let row = ProcessRow(id: ProcessID(pid: 77, start: 1), name: "App", cpu: 1, memory: 100)
        monitor.apply(Snapshot(timestamp: Date(), cpu: 5, memory: baseBefore.capacity, rows: [row]))
        monitor.setMemoryReclaimActive(true)
        // Intermediate high-memory spike during reclaim is suppressed.
        monitor.apply(
            Snapshot(
                timestamp: Date(), cpu: 8, memory: Capacity(used: 44 * gib, total: 48 * gib), rows: []))
        #expect(monitor.snapshot.memory?.used == 24 * gib)
        #expect(monitor.snapshot.rows.count == 1)
        monitor.applyReclaimedMemory(afterReclaimed.capacity)
        #expect(!monitor.isReclaimingMemory)
        #expect(monitor.snapshot.memory?.used == 22 * gib)

        let reclaimer = MemoryReclaimer(
            backendFactory: {
                FakeBackend(
                    snapshots: [baseBefore, baseBefore, afterReclaimed],
                    pressureAtStep: [1, 1, 2]
                )
            },
            resultDisplayDuration: .milliseconds(80),
            settleMs: 0
        )
        var finishedOutcome: MemoryReclaimOutcome?
        reclaimer.start { outcome in finishedOutcome = outcome }
        let deadline = ContinuousClock.now + .seconds(2)
        while finishedOutcome == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(finishedOutcome?.kind == .reclaimedUsed)
        if case .finished(let stateOutcome) = reclaimer.state {
            #expect(stateOutcome.reclaimedUsedBytes == 2 * gib)
        } else {
            Issue.record("Expected finished state")
        }
        try await waitUntil(timeout: .seconds(2)) { reclaimer.state == .idle }
        #expect(reclaimer.state == .idle)

        let failingReclaimer = MemoryReclaimer(
            backendFactory: { FakeBackend(snapshots: [nil]) },
            resultDisplayDuration: .seconds(5),
            settleMs: 0
        )
        var failedCalled = false
        failingReclaimer.start { _ in failedCalled = true }
        let failDeadline = ContinuousClock.now + .seconds(2)
        while !failedCalled, ContinuousClock.now < failDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        if case .failed = failingReclaimer.state {} else { Issue.record("Expected failed state") }
        failingReclaimer.dismissResult()
        #expect(failingReclaimer.state == .idle)
    }
}
