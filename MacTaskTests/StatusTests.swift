import AppKit
import ServiceManagement
import SwiftUI
import Testing

@testable import MacTask

struct StatusTests {
    @Test func ringAndSpeedLabels() {
        #expect(StatusReading().cpuText == "–")
        #expect(StatusReading(cpu: 0).cpuText == "00")
        #expect(StatusReading(cpu: 6.7).cpuText == "07")
        #expect(StatusReading(cpu: 37.2).cpuText == "37")
        #expect(StatusReading(cpu: 100).cpuText == "100")
        #expect(NetworkSpeed.format(0) == "0 B/s")
        #expect(NetworkSpeed.format(1023) == "1023 B/s")
        #expect(NetworkSpeed.format(1024) == "1.0 K/s")
        #expect(NetworkSpeed.format(11674) == "11.4 K/s")
        #expect(NetworkSpeed.format(1_572_864) == "1.5 M/s")
        #expect(NetworkSpeed.format(1_073_741_824) == "1.0 G/s")
    }

    @Test func trafficUsesMatchingInterfacesAndActualElapsedTime() {
        let initial = NetworkTraffic(
            time: 4,
            interfaces: [
                1: .init(sent: 10, received: 20),
                2: .init(sent: 50, received: 30),
                3: .init(sent: 1000, received: 1000),
                4: .init(sent: 2000, received: 3000),
            ])
        let next = NetworkTraffic(
            time: 6.5,
            interfaces: [
                1: .init(sent: 110, received: 220),
                2: .init(sent: 100, received: 80),
                3: .init(sent: 0, received: 0),
                5: .init(sent: 1_000_000, received: 2_000_000),
            ])
        #expect(next.speed(since: initial) == NetworkSpeed(upload: 60, download: 100))
        #expect(initial.speed(since: initial) == nil)
        #expect(initial.speed(since: next) == nil)
        let offline = NetworkTraffic(time: 9, interfaces: [:])
        #expect(offline.speed(since: next) == NetworkSpeed(upload: 0, download: 0))
    }

    @Test func linkNameParsesSockaddrDLAndRejectsInvalidBuffers() throws {
        var bytes = [UInt8](
            repeating: 0, count: MemoryLayout<if_msghdr2>.size + MemoryLayout<sockaddr_dl>.size + 8)
        let sdlOffset = MemoryLayout<if_msghdr2>.size
        var sdl = sockaddr_dl()
        sdl.sdl_family = UInt8(AF_LINK)
        sdl.sdl_nlen = 3
        withUnsafeBytes(of: &sdl) { src in
            for i in 0..<src.count { bytes[sdlOffset + i] = src[i] }
        }
        let dataOffset = sdlOffset + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
        for (i, ch) in "en0".utf8.enumerated() { bytes[dataOffset + i] = ch }

        bytes.withUnsafeBytes { raw in
            #expect(NetworkTraffic.linkName(in: raw, messageOffset: 0, messageLength: raw.count) == "en0")
            #expect(NetworkTraffic.linkName(in: raw, messageOffset: 0, messageLength: sdlOffset + 2) == nil)
        }

        // Non-AF_LINK family must be rejected.
        bytes[sdlOffset + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_family)!] = UInt8(AF_INET)
        bytes.withUnsafeBytes { raw in
            #expect(NetworkTraffic.linkName(in: raw, messageOffset: 0, messageLength: raw.count) == nil)
        }

        // Real sampling should read valid counters without throwing.
        let snapshot = try NetworkTraffic.read()
        #expect(snapshot.time > 0)
    }

    @Test func displayKeyDeduplicatesUnchangedVisualState() {
        let a = StatusReading(cpu: 12.1, speed: NetworkSpeed(upload: 1024, download: 2048))
        let b = StatusReading(cpu: 12.4, speed: NetworkSpeed(upload: 1025, download: 2049))
        let c = StatusReading(cpu: 12.6, speed: NetworkSpeed(upload: 1025, download: 2049))
        #expect(a.displayKey == b.displayKey)
        #expect(a.displayKey != c.displayKey)
        #expect(a.accessibilityLabel.contains("12"))
    }

    @MainActor @Test func imageIsDynamicAndFixedWidth() throws {
        let reading = StatusReading(cpu: 7, speed: NetworkSpeed(upload: 11674, download: 68200))
        let first = reading.menuImage()
        #expect(first.isTemplate)
        #expect(first.size == StatusReading.menuImageSize)
        let full = StatusReading(cpu: 100, speed: NetworkSpeed(upload: 0, download: 0)).menuImage()
        #expect(full.size == first.size)
        let firstData = try #require(first.tiffRepresentation)
        let fullData = try #require(full.tiffRepresentation)
        #expect(firstData != fullData)
    }

    @MainActor private func waitUntil(
        timeout: Duration = .seconds(3), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor @Test func statusRunsWithNoVisibleWindowsAndResetsAfterSleep() async throws {
        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        try await waitUntil { monitor.status.cpu != nil && monitor.status.speed != nil }
        #expect(monitor.snapshot.timestamp == nil)
        #expect(monitor.status.cpu != nil)
        #expect(monitor.status.networkError == nil)
        let rate = try #require(monitor.status.speed)
        #expect(rate.upload >= 0 && rate.download >= 0)
        monitor.setSleeping(true)
        #expect(monitor.status.cpu == nil)
        #expect(monitor.status.speed == nil)
        monitor.setSleeping(false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(monitor.status.speed == nil)
        try await waitUntil { monitor.status.speed != nil }
        #expect(monitor.status.speed != nil)
        #expect(monitor.snapshot.timestamp == nil)
    }

    @MainActor @Test func menuPopoverPanelSupportsFullscreenSpacesAndClampsFrame() {
        let panel = MenuPopoverPanel()
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.level == .popUpMenu)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!panel.isReleasedWhenClosed)
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Normal centered positioning below menu bar.
        let centered = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 900, y: 876, width: 68, height: 24),
            screenFrame: screen,
            menuHeight: 24
        )
        #expect(centered.origin.x == 764)
        #expect(centered.maxY == 871)

        // Right-edge clamping when status icon is near top-right corner of screen.
        let clampedRight = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 1360, y: 876, width: 68, height: 24),
            screenFrame: screen,
            menuHeight: 24
        )
        #expect(clampedRight.maxX == 1432)
        #expect(clampedRight.maxY == 871)

        // Left-edge clamping on narrow/secondary screen.
        let clampedLeft = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 10, y: 876, width: 68, height: 24),
            screenFrame: screen,
            menuHeight: 24
        )
        #expect(clampedLeft.minX == 8)

        // Cross-display / hidden fullscreen menu bar fallback (anchor == nil) docks cleanly at top-right.
        let fallback = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: nil,
            screenFrame: screen,
            menuHeight: 24
        )
        #expect(fallback.maxX == 1428)
        #expect(fallback.maxY == 871)

        // Anchor above menu bar bottom must still stay below menu bar.
        let highAnchor = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 900, y: 895, width: 68, height: 24),
            screenFrame: screen,
            menuHeight: 24
        )
        #expect(highAnchor.maxY == 871)

        // Suppress immediate reopen when resign-key dismissed the panel during a status-icon click.
        let anchor = NSRect(x: 900, y: 876, width: 68, height: 24)
        #expect(
            StatusBarPanelLayout.shouldSuppressReopen(
                closedAt: 10.0, now: 10.05, mouseLocation: NSPoint(x: 920, y: 888), anchor: anchor))
        #expect(
            !StatusBarPanelLayout.shouldSuppressReopen(
                closedAt: 10.0, now: 10.30, mouseLocation: NSPoint(x: 920, y: 888), anchor: anchor))
        #expect(
            !StatusBarPanelLayout.shouldSuppressReopen(
                closedAt: 10.0, now: 10.05, mouseLocation: NSPoint(x: 500, y: 500), anchor: anchor))
        #expect(
            !StatusBarPanelLayout.shouldSuppressReopen(
                closedAt: nil, now: 10.05, mouseLocation: NSPoint(x: 920, y: 888), anchor: anchor))

        // Outside-click dismissal rules protect both the panel frame and the status bar anchor.
        let panelFrame = NSRect(x: 764, y: 551, width: 340, height: 320)
        #expect(
            !StatusBarPanelLayout.shouldDismissOnClick(
                location: NSPoint(x: 100, y: 100), panelFrame: panelFrame, anchor: anchor,
                isPanelWindow: true, isAnchorWindow: false))
        #expect(
            !StatusBarPanelLayout.shouldDismissOnClick(
                location: NSPoint(x: 100, y: 100), panelFrame: panelFrame, anchor: anchor,
                isPanelWindow: false, isAnchorWindow: true))
        #expect(
            !StatusBarPanelLayout.shouldDismissOnClick(
                location: NSPoint(x: 820, y: 650), panelFrame: panelFrame, anchor: anchor,
                isPanelWindow: false, isAnchorWindow: false))
        #expect(
            !StatusBarPanelLayout.shouldDismissOnClick(
                location: NSPoint(x: 920, y: 888), panelFrame: panelFrame, anchor: anchor,
                isPanelWindow: false, isAnchorWindow: false))
        #expect(
            StatusBarPanelLayout.shouldDismissOnClick(
                location: NSPoint(x: 200, y: 200), panelFrame: panelFrame, anchor: anchor,
                isPanelWindow: false, isAnchorWindow: false))

        // Secondary click recognizes both right-click and Control+Left-Click.
        #expect(StatusBarPanelLayout.isSecondaryClick(eventType: .rightMouseUp, modifiers: []))
        #expect(StatusBarPanelLayout.isSecondaryClick(eventType: .leftMouseUp, modifiers: [.control]))
        #expect(!StatusBarPanelLayout.isSecondaryClick(eventType: .leftMouseUp, modifiers: []))
        #expect(!StatusBarPanelLayout.isSecondaryClick(eventType: nil, modifiers: [.control]))
    }

    @MainActor @Test func loginItemManagerValidatesInstallPathAndHandlesLifecycle() async throws {
        // Verify SMAppService.Status mapping and safe read-only status lookup.
        #expect(MainAppLoginItemService.map(.notRegistered) == .notRegistered)
        #expect(MainAppLoginItemService.map(.enabled) == .enabled)
        #expect(MainAppLoginItemService.map(.requiresApproval) == .requiresApproval)
        #expect(MainAppLoginItemService.map(.notFound) == .notFound)
        _ = MainAppLoginItemService().currentStatus()

        final class MockLoginService: LoginItemService, @unchecked Sendable {
            private let lock = NSLock()
            var status: LoginItemStatus = .notRegistered
            var nextError: Error?
            var openedSettingsCount = 0
            var registerCount = 0
            var unregisterDelay: Duration?

            func currentStatus() -> LoginItemStatus { lock.withLock { status } }
            func register() throws {
                try lock.withLock {
                    registerCount += 1
                    if let nextError { throw nextError }
                    status = .enabled
                }
            }
            func unregister() async throws {
                let delay = lock.withLock { unregisterDelay }
                if let delay { try? await Task.sleep(for: delay) }
                try lock.withLock {
                    if let nextError { throw nextError }
                    status = .notRegistered
                }
            }
            func openSystemSettings() { lock.withLock { openedSettingsCount += 1 } }
        }

        let service = MockLoginService()
        // Reject enabling when not installed in /Applications (using default bundlePathProvider too).
        let defaultPathManager = LoginItemManager(service: service, observeAppActivation: false)
        await defaultPathManager.setEnabled(true)
        #expect(!defaultPathManager.enabled)
        #expect(defaultPathManager.message?.contains("应用程序") == true)

        let nonApps = LoginItemManager(
            service: service, bundlePathProvider: { "/Users/test/Downloads/MacTask.app" },
            observeAppActivation: false)
        #expect(!nonApps.enabled)
        await nonApps.setEnabled(true)
        #expect(!nonApps.enabled)
        #expect(nonApps.message?.contains("应用程序") == true)

        // Enable, activation notification refresh, re-entrancy guard, requiresApproval, and error paths.
        let center = NotificationCenter()
        do {
            let manager = LoginItemManager(
                service: service, bundlePathProvider: { "/Applications/MacTask.app" },
                notificationCenter: center, observeAppActivation: true)
            await manager.toggle()
            #expect(manager.enabled)
            #expect(!manager.needsApproval)
            #expect(manager.message == nil)

            // Guard concurrent re-entrant mutation while an async unregister is in flight.
            service.unregisterDelay = .milliseconds(120)
            let pending = Task { await manager.toggle() }
            try await waitUntil { manager.updating }
            let countBefore = service.registerCount
            await manager.setEnabled(true)
            #expect(service.registerCount == countBefore)
            await pending.value
            service.unregisterDelay = nil
            #expect(!manager.enabled)

            // Activation notification refreshes approval state automatically.
            service.status = .requiresApproval
            center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            try await waitUntil { manager.needsApproval }
            #expect(manager.enabled)
            #expect(manager.needsApproval)
            #expect(manager.message?.contains("登录项") == true)
            manager.openApprovalSettings()
            #expect(service.openedSettingsCount == 1)

            service.status = .notRegistered
            service.nextError = NSError(
                domain: "LoginTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "注册失败"])
            await manager.setEnabled(true)
            #expect(!manager.enabled)
            #expect(manager.message == "注册失败")
        }
        // Posting after manager deallocation must be a clean no-op (observer removed in deinit).
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @MainActor @Test func statusBarContextMenuReflectsUpdateAndLoginStates() async {
        final class StaticLoginService: LoginItemService, @unchecked Sendable {
            private let lock = NSLock()
            var status: LoginItemStatus = .notRegistered
            func currentStatus() -> LoginItemStatus { lock.withLock { status } }
            func register() throws {}
            func unregister() async throws {}
            func openSystemSettings() {}
        }
        struct StaticManifestTransport: UpdateTransport {
            let json: Data
            func fetchData(from url: URL, timeout: TimeInterval) async throws -> Data { json }
            func downloadFile(
                from url: URL, timeout: TimeInterval, onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> URL {
                URL(fileURLWithPath: "/tmp/unused.zip")
            }
        }

        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        let manifestJSON = Data(
            """
            {
              "version": "9.9.9",
              "build": "99",
              "tag": "v9.9.9",
              "minimumSystemVersion": "14.0",
              "archive": {
                "name": "MacTask-9.9.9.zip",
                "url": "https://github.com/yuhuotech/mactask/releases/download/v9.9.9/MacTask-9.9.9.zip",
                "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                "size": 1024
              }
            }
            """.utf8)
        let updater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 1),
            sources: [
                UpdateSource(
                    id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 5, downloadTimeout: 5)
            ],
            transport: StaticManifestTransport(json: manifestJSON))
        let loginService = StaticLoginService()
        let loginItem = LoginItemManager(service: loginService, observeAppActivation: false)
        let controller = StatusBarController(monitor: monitor, updater: updater, loginItem: loginItem)

        let initialMenu = controller.buildContextMenu()
        let initialTitles = initialMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(initialTitles == ["打开主窗口", "检查更新…", "开机自动启动", "退出 MacTask"])
        #expect(initialMenu.items.first { $0.title == "开机自动启动" }?.state == .off)

        await updater.checkForUpdates(userInitiated: true)
        loginService.status = .requiresApproval
        let updatedMenu = controller.buildContextMenu()
        let updatedTitles = updatedMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(updatedTitles == ["打开主窗口", "更新至 v9.9.9 并重启", "开机自动启动", "打开登录项设置…", "退出 MacTask"])
        #expect(updatedMenu.items.first { $0.title == "开机自动启动" }?.state == .on)
        controller.menuDidClose(updatedMenu)

        // 面板未展示时调用 closePopover 必须保持幂等，不误关闭已有状态。
        #expect(!controller.isPanelShown)
        controller.closePopover()
        #expect(!controller.isPanelShown)
    }

    @MainActor @Test func popoverHeightMeasurementMatchesSwiftUIContentAcrossDynamicStates() async throws {
        final class StaticLoginService: LoginItemService, @unchecked Sendable {
            func currentStatus() -> LoginItemStatus { .notRegistered }
            func register() throws {}
            func unregister() async throws {}
            func openSystemSettings() {}
        }
        final class DynamicManifestTransport: UpdateTransport, @unchecked Sendable {
            private let lock = NSLock()
            var mode: Result<Data, Error>
            init(mode: Result<Data, Error>) { self.mode = mode }
            func setMode(_ next: Result<Data, Error>) { lock.withLock { mode = next } }
            func fetchData(from url: URL, timeout: TimeInterval) async throws -> Data {
                try lock.withLock { try mode.get() }
            }
            func downloadFile(
                from url: URL, timeout: TimeInterval, onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> URL {
                URL(fileURLWithPath: "/tmp/unused.zip")
            }
        }

        let fm = FileManager.default
        let watchdogFile = fm.temporaryDirectory.appendingPathComponent(
            "mactask-wd-panel-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: watchdogFile) }

        let monitor = Monitor(mainOcclusionGrace: .zero)
        let watchdog = CPUWatchdogController(storageURL: watchdogFile, currentPID: 999)
        watchdog.setMonitorPollingActive(true)
        defer {
            monitor.setSleeping(true)
            watchdog.setSleeping(true)
        }

        let manifestJSON = Data(
            """
            {
              "version": "9.9.9",
              "build": "99",
              "tag": "v9.9.9",
              "minimumSystemVersion": "14.0",
              "archive": {
                "name": "MacTask-9.9.9.zip",
                "url": "https://github.com/yuhuotech/mactask/releases/download/v9.9.9/MacTask-9.9.9.zip",
                "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                "size": 1024
              }
            }
            """.utf8)
        let transport = DynamicManifestTransport(mode: .success(manifestJSON))
        let updater = Updater(
            currentVersion: AppVersion(major: 0, minor: 2, patch: 14),
            sources: [
                UpdateSource(
                    id: "direct", displayName: "GitHub 直连", proxyPrefix: nil, checkTimeout: 5, downloadTimeout: 5)
            ],
            transport: transport
        )
        let loginItem = LoginItemManager(service: StaticLoginService(), observeAppActivation: false)
        let controller = StatusBarController(
            monitor: monitor, updater: updater, loginItem: loginItem, watchdog: watchdog)

        // 1. sizingOptions = [] 时必须通过 sizeThatFits 得到真实完整高度（> 500pt），绝不能落回 0 或被截断的 440pt。
        let baseHeight = controller.measuredPopoverHeight()
        #expect(baseHeight > 500 && baseHeight < 700)
        await Task.yield()

        // 2. 填充 5 行进程后与空态高度严格一致（rowsMinHeight == 143pt），避免首帧出现 3pt 高度跳动。
        monitor.setVisible(.panel, true)
        var fiveRows: [ProcessRow] = []
        let rowMemoryBytes: UInt64 = 128 * 1_048_576
        for idx in 1...5 {
            let pid = Int32(100 + idx)
            let cpu = Double(30 - idx * 4)
            fiveRows.append(
                ProcessRow(
                    id: ProcessID(pid: pid, start: 1),
                    name: "SampleApp\(idx)",
                    cpu: cpu,
                    memory: rowMemoryBytes
                )
            )
        }
        let usedMemoryBytes: UInt64 = 16 * 1_073_741_824
        let totalMemoryBytes: UInt64 = 32 * 1_073_741_824
        let usedDiskBytes: UInt64 = 400_000_000_000
        let totalDiskBytes: UInt64 = 1_000_000_000_000
        monitor.apply(
            Snapshot(
                timestamp: Date(timeIntervalSince1970: 1000),
                cpu: 22.5,
                memory: Capacity(used: usedMemoryBytes, total: totalMemoryBytes),
                disk: Capacity(used: usedDiskBytes, total: totalDiskBytes),
                rows: fiveRows
            )
        )
        let withFiveRowsHeight = controller.measuredPopoverHeight()
        #expect(abs(withFiveRowsHeight - baseHeight) <= 0.5)
        await Task.yield()

        // 3. 启用 CPU 守护规则后，测量高度必须随守护状态栏完整增高；删除规则后回落至基线高度。
        let rule = CPUWatchdogRule(
            name: "RunawayApp",
            targetKind: .application,
            appBundlePath: "/Applications/Runaway.app",
            cpuThreshold: 80,
            consecutiveChecks: 2,
            checkIntervalSeconds: 2,
            action: .notifyOnly,
            cooldownSeconds: 60,
            sendSystemNotification: false
        )
        watchdog.addOrUpdateRule(rule)
        let withWatchdogHeight = controller.measuredPopoverHeight()
        #expect(withWatchdogHeight >= baseHeight + 30)

        watchdog.deleteRule(id: rule.id)
        let afterDeleteWatchdogHeight = controller.measuredPopoverHeight()
        #expect(abs(afterDeleteWatchdogHeight - baseHeight) <= 0.5)
        await Task.yield()

        // 4. 端到端验证真实 showPopover -> 可见态自动 schedulePanelResize/repositionPanel -> 收起态变更 -> 重开即正确高度。
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main ?? NSScreen.screens.first
        {
            defer { controller.closePopover(restoreFocus: false) }
            let maxAvailableHeight = max(
                1, screen.frame.height - NSStatusBar.system.thickness - StatusBarPanelLayout.screenMargin * 2)
            let expectedBaseFrameHeight = min(baseHeight, maxAvailableHeight)
            let expectedExpandedFrameHeight = min(withWatchdogHeight, maxAvailableHeight)

            controller.showPopover()
            #expect(controller.isPanelShown)
            #expect(controller.panelFrame.width == 356)
            #expect(abs(controller.panelFrame.height - expectedBaseFrameHeight) <= 1)

            // 弹窗可见时新增守护规则，应由 MenuPanel.onChange 驱动 schedulePanelResize 自动拉高窗口。
            watchdog.addOrUpdateRule(rule)
            try await waitUntil(timeout: .seconds(2)) {
                abs(controller.panelFrame.height - expectedExpandedFrameHeight) <= 1
            }
            #expect(abs(controller.panelFrame.height - expectedExpandedFrameHeight) <= 1)

            // 弹窗可见时删除守护规则，应自动收缩回初始高度。
            watchdog.deleteRule(id: rule.id)
            try await waitUntil(timeout: .seconds(2)) {
                abs(controller.panelFrame.height - expectedBaseFrameHeight) <= 1
            }
            #expect(abs(controller.panelFrame.height - expectedBaseFrameHeight) <= 1)

            // 弹窗收起期间新增守护规则，重开时必须立即按新内容高度展开，不能复用陈旧缓存高度。
            controller.closePopover(restoreFocus: false)
            #expect(!controller.isPanelShown)
            watchdog.addOrUpdateRule(rule)
            controller.showPopover()
            #expect(controller.isPanelShown)
            #expect(abs(controller.panelFrame.height - expectedExpandedFrameHeight) <= 1)
            controller.closePopover(restoreFocus: false)
            #expect(!controller.isPanelShown)
            watchdog.deleteRule(id: rule.id)
        }

        // 5. 更新横幅出现（.available / .failed）及关键告警出现时，高度必须按内容动态扩张并在清除后恢复。
        monitor.setVisible(.panel, true)
        await updater.checkForUpdates(userInitiated: true)
        let withUpdateHeight = controller.measuredPopoverHeight()
        #expect(withUpdateHeight >= baseHeight + 40)

        transport.setMode(
            .failure(
                NSError(
                    domain: "UpdateTest",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: "检查更新失败：网络连接超时或镜像源响应异常，请稍后点击重试或切换网络后再次尝试检查。"
                    ]
                )))
        await updater.checkForUpdates(userInitiated: true)
        let withLongErrorHeight = controller.measuredPopoverHeight()
        #expect(withLongErrorHeight > baseHeight + 30)

        monitor.apply(
            Snapshot(
                timestamp: Date(timeIntervalSince1970: 1002),
                cpu: 22.5,
                rows: fiveRows,
                warnings: ["系统采样接口临时受限，部分资源读数可能延迟更新"]
            )
        )
        await Task.yield()
        let withWarningHeight = controller.measuredPopoverHeight()
        #expect(withWarningHeight > withLongErrorHeight + 20)

        monitor.apply(
            Snapshot(
                timestamp: Date(timeIntervalSince1970: 1004),
                cpu: 22.5,
                rows: fiveRows,
                warnings: []
            )
        )
        await Task.yield()
        let afterClearWarningHeight = controller.measuredPopoverHeight()
        #expect(abs(afterClearWarningHeight - withLongErrorHeight) <= 0.5)
    }

    @Test func themeLoadLevelsPaletteAndSparklineMath() {
        // LoadLevel threshold classification for resource ratio and per-process CPU.
        #expect(LoadLevel.forRatio(nil) == .normal)
        #expect(LoadLevel.forRatio(0.65, resource: .cpu) == .normal)
        #expect(LoadLevel.forRatio(0.75, resource: .cpu) == .elevated)
        #expect(LoadLevel.forRatio(0.90, resource: .cpu) == .critical)
        #expect(LoadLevel.forRatio(0.85, resource: .disk) == .normal)
        #expect(LoadLevel.forRatio(0.90, resource: .disk) == .elevated)
        #expect(LoadLevel.forRatio(0.95, resource: .disk) == .critical)
        #expect(LoadLevel.normal.label == "状态正常")
        #expect(LoadLevel.elevated.label == "负载偏高")
        #expect(LoadLevel.critical.label == "负载过高")
        #expect(LoadLevel.forProcessCPU(nil) == .normal)
        #expect(LoadLevel.forProcessCPU(12) == .normal)
        #expect(LoadLevel.forProcessCPU(35) == .elevated)
        #expect(LoadLevel.forProcessCPU(80) == .critical)

        // Adaptive light/dark palette coverage across all resources and load levels.
        for scheme in [ColorScheme.light, .dark] {
            for resource in Resource.allCases {
                for level in [LoadLevel.normal, .elevated, .critical] {
                    let pair = Theme.metricGradient(resource, level: level, scheme: scheme)
                    _ = pair.linear
                    _ = pair.ring
                    #expect(Theme.metricAccent(resource, level: level, scheme: scheme) == pair.start)
                }
            }
            _ = Theme.uploadColor(for: scheme)
            _ = Theme.downloadColor(for: scheme)
            _ = Theme.networkAccent(for: scheme)
            _ = Theme.statusGood(for: scheme)
            _ = Theme.windowCanvas(for: scheme)
            _ = Theme.cardFill(for: scheme)
            _ = Theme.popoverCardFill(for: scheme)
            _ = Theme.wellFill(for: scheme)
            _ = Theme.hoverFill(for: scheme)
            _ = Theme.sidebarSelectionFill(for: scheme)
            _ = Theme.sidebarSelectionStroke(for: scheme)
            _ = Theme.trackFill(for: scheme)
            _ = Theme.cardStroke(for: scheme)
            _ = Theme.cardShadow(for: scheme)
            _ = Theme.subtleSeparator(for: scheme)
            #expect(Theme.processCPUAccent(for: nil, scheme: scheme) == nil)
            #expect(Theme.processCPUAccent(for: 3.2, scheme: scheme) == nil)
            #expect(Theme.processCPUAccent(for: 12, scheme: scheme) != nil)
            #expect(Theme.processCPUAccent(for: 55, scheme: scheme) != nil)
            #expect(Theme.processCPUAccent(for: 92, scheme: scheme) != nil)
        }
        #expect(Theme.processCPUNSColor(for: nil) == nil)
        #expect(Theme.processCPUNSColor(for: 4.9) == nil)
        #expect(Theme.processCPUNSColor(for: 15) == NSColor.systemBlue)
        #expect(Theme.processCPUNSColor(for: 50) == NSColor.systemOrange)
        #expect(Theme.processCPUNSColor(for: 95) == NSColor.systemRed)

        // Sparkline point projection and smooth Bezier path generation.
        let now = Date(timeIntervalSince1970: 1000)
        #expect(SparklineMath.points(from: [], in: CGSize(width: 120, height: 40)).isEmpty)
        #expect(
            SparklineMath.points(from: [CPUPoint(date: now, value: 20)], in: CGSize(width: 120, height: 40))
                .isEmpty)
        #expect(SparklineMath.smoothPath(through: []).isEmpty)

        let twoPoints = SparklineMath.points(
            from: [
                CPUPoint(date: now.addingTimeInterval(-30), value: 0),
                CPUPoint(date: now, value: 100),
            ],
            in: CGSize(width: 120, height: 40),
            insetX: 6,
            insetY: 4
        )
        #expect(twoPoints.count == 2)
        #expect(twoPoints[0].x == 60)
        #expect(twoPoints[0].y == 36)
        #expect(twoPoints[1].x == 114)
        #expect(twoPoints[1].y == 4)
        #expect(!SparklineMath.smoothPath(through: twoPoints).isEmpty)

        let multiPoints = SparklineMath.points(
            from: [
                CPUPoint(date: now.addingTimeInterval(-60), value: 10),
                CPUPoint(date: now.addingTimeInterval(-30), value: 50),
                CPUPoint(date: now, value: 80),
            ],
            in: CGSize(width: 120, height: 40),
            insetY: 4
        )
        #expect(multiPoints.count == 3)
        #expect(!SparklineMath.smoothPath(through: multiPoints).isEmpty)

        // Resource formatted KPI & ring helpers.
        var snapshot = Snapshot()
        snapshot.cpu = 24.6
        snapshot.memory = Capacity(used: 16 * 1_073_741_824, total: 32 * 1_073_741_824)
        snapshot.disk = Capacity(used: 400_000_000_000, total: 1_000_000_000_000)
        #expect(Resource.cpu.primaryValue(snapshot) == "24.6%")
        #expect(Resource.cpu.secondaryValue(snapshot) == nil)
        #expect(Resource.cpu.ringCenterText(snapshot) == "25%")
        #expect(Resource.memory.primaryValue(snapshot) == "16.0 GB")
        #expect(Resource.memory.secondaryValue(snapshot) == "/ 32.0 GB")
        #expect(Resource.memory.ringCenterText(snapshot) == "50%")
        #expect(Resource.memory.compactSubtitle(snapshot) == "16.0 GB")
        #expect(Resource.disk.ringCenterText(snapshot) == "40%")
        #expect(Resource.disk.compactSubtitle(snapshot).hasPrefix("剩 "))
        #expect(Resource.cpu.loadLevel(snapshot) == .normal)
        #expect(UInt64(500_000_000).compactDiskSize == "500 MB")
        #expect(UInt64(42_800_000_000).compactDiskSize == "42.8 GB")
        #expect(UInt64(796_090_000_000).compactDiskSize == "796 GB")
        #expect(UInt64(1_000_000_000_000).compactDiskSize == "1 TB")
        #expect(UInt64(1_520_000_000_000).compactDiskSize == "1.52 TB")
    }
}
