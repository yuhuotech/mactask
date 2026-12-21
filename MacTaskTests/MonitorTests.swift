import AppKit
import Testing

@testable import MacTask

struct MonitorTests {
    private func row(_ pid: Int32, _ cpu: Double?, _ memory: UInt64?, start: Int64 = 1) -> ProcessRow {
        ProcessRow(id: ProcessID(pid: pid, start: start), name: "App \(pid)", cpu: cpu, memory: memory)
    }

    @Test func cpuUsesRealElapsedTimeAndAllowsMultipleCores() {
        #expect(ProcessRow.percent(current: 350, previous: 50, elapsed: 150) == 200)
        #expect(ProcessRow.percent(current: 25, previous: nil, elapsed: 1) == nil)
        #expect(ProcessRow.percent(current: 25, previous: 26, elapsed: 1) == nil)
        #expect(ProcessRow.percent(current: 25, previous: 25, elapsed: 0) == nil)
    }

    @Test func machineLoadHandlesWrappingCounters() {
        let start = CPUTicks(user: UInt32.max, system: 100, idle: 50, nice: 5)
        let end = CPUTicks(user: 0, system: 101, idle: 56, nice: 5)
        #expect(end.percent(since: start) == 25)
        #expect(start.percent(since: start) == nil)
    }

    @Test func sortAndSearch() {
        let rows = [row(42, nil, nil), row(3, 7, 600), row(2, 7, 100), row(15, 10, 550)]
        let snapshot = Snapshot(rows: rows.sorted(by: ProcessOrder().precedes))
        #expect(snapshot.rows.map(\.id.pid) == [15, 2, 3, 42])
        #expect(snapshot.top.map(\.id.pid) == [15, 2, 3])
        #expect(snapshot.filtered(query: "  aPP 1 ", order: .init()).map(\.id.pid) == [15])
        #expect(snapshot.filtered(query: "42", order: .init()).map(\.id.pid) == [42])
        #expect(snapshot.filtered(query: "", order: .init(column: .memory)).map(\.id.pid) == [3, 15, 2, 42])
        #expect(snapshot.filtered(query: "", order: .init(ascending: true)).map(\.id.pid) == [2, 3, 15, 42])
    }

    @MainActor @Test func selectionSurvivesSortingButNotPIDReuse() {
        let monitor = Monitor()
        let first = row(5, 100, 123)
        monitor.apply(Snapshot(rows: [first]))
        monitor.query = "unrelated"
        monitor.locate(first)
        #expect(monitor.query.isEmpty)
        #expect(monitor.selection == first.id)
        monitor.apply(Snapshot(rows: [row(7, 110, 150), first]))
        #expect(monitor.selection == first.id)
        monitor.apply(Snapshot(rows: [row(5, 0, 100, start: 2)]))
        #expect(monitor.selection == nil)
        #expect(monitor.notice == "所选进程已退出")
        monitor.locate(first)
        #expect(monitor.reveal == nil)
        #expect(monitor.notice == "该进程已退出")
    }

    @MainActor @Test func limitsHistoryAndClearsGaps() {
        let monitor = Monitor()
        let now = Date()
        for i in 0...65 {
            monitor.apply(Snapshot(timestamp: now.addingTimeInterval(Double(i)), cpu: 50))
        }
        #expect(monitor.history.count == 61)
        monitor.apply(Snapshot(timestamp: now.addingTimeInterval(80), cpu: 10))
        #expect(monitor.history.map(\.value) == [10])
    }

    @Test func liveSamplerReadsCurrentProcessAndResets() async throws {
        let sampler = SystemSampler()
        let first = await sampler.sample(reset: true)
        #expect(first.cpu == nil)
        #expect(first.top.isEmpty)
        #expect(first.processError == nil)
        #expect(first.memory?.total == ProcessInfo.processInfo.physicalMemory)
        #expect(try #require(first.disk).total > 0)
        let initial = try #require(first.rows.first { $0.id.pid == getpid() })
        #expect(try #require(initial.memory) > 0)
        // XNU 对非特权进程的 host_statistics(HOST_CPU_LOAD_INFO) 存在 1 秒缓存窗口，需跨窗口采样。
        try await Task.sleep(for: .milliseconds(1100))
        let next = await sampler.sample(reset: false)
        let load = try #require(next.cpu)
        #expect((0...100).contains(load))
        #expect(next.rows.first { $0.id == initial.id }?.cpu != nil)
        #expect(next.top.count == 5)
        #expect(next.top.map(\.id) == next.rows.prefix(5).map(\.id))
        #expect(next.rows.map(\.id) == next.rows.sorted(by: ProcessOrder().precedes).map(\.id))
        let resumed = await sampler.sample(reset: true)
        #expect(resumed.top.isEmpty)
        #expect(resumed.cpu == nil)
    }

    @MainActor private func waitUntil(
        timeout: Duration = .seconds(4), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor @Test func sharedPollingStopsAndRestarts() async throws {
        let monitor = Monitor(mainOcclusionGrace: .zero)
        monitor.setVisible(.main, true)
        defer {
            monitor.setVisible(.main, false)
            monitor.setVisible(.panel, false)
        }
        try await waitUntil { monitor.snapshot.cpu != nil && monitor.snapshot.timestamp != nil }
        let sampled = try #require(monitor.snapshot.timestamp)
        #expect(monitor.snapshot.cpu != nil)
        monitor.setVisible(.panel, true)
        monitor.setVisible(.main, false)
        #expect(monitor.snapshot.timestamp == sampled)
        try await waitUntil { monitor.snapshot.timestamp.map { $0 > sampled } == true }
        let updated = try #require(monitor.snapshot.timestamp)
        #expect(updated > sampled)
        monitor.setVisible(.panel, false)
        try await Task.sleep(for: .milliseconds(2500))
        #expect(monitor.snapshot.timestamp == updated)
        // 重新恢复可见时保留已有列表不闪白，并在后台平滑刷新。
        let previousRows = monitor.snapshot.rows
        monitor.setVisible(.main, true)
        #expect(monitor.snapshot.rows.count == previousRows.count)
        try await waitUntil { monitor.snapshot.timestamp.map { $0 > updated } == true }
        #expect(monitor.snapshot.timestamp.map { $0 > updated } == true)
        // 休眠唤醒后会清空陈旧快照重新采集。
        monitor.setSleeping(true)
        #expect(monitor.snapshot.timestamp == nil)
        monitor.setSleeping(false)
        #expect(monitor.snapshot.timestamp == nil)
    }

    @MainActor @Test func dockVisibilityFollowsMainWindowCloseOnly() async throws {
        let monitor = Monitor(mainOcclusionGrace: .milliseconds(150))
        defer { monitor.setSleeping(true) }
        var events: [Bool] = []
        monitor.onDockVisibilityChange = { events.append($0) }

        monitor.mainWindowDidOpen(nil)
        monitor.setVisible(.main, true)
        #expect(monitor.isMainWindowOpen)
        #expect(monitor.mainVisible)
        #expect(events == [true])

        // 仅短时遮挡或切全屏时：不隐藏 Dock 图标，且在宽限期内保持采样不断流。
        monitor.setVisible(.main, false)
        #expect(monitor.isMainWindowOpen)
        #expect(monitor.mainVisible)
        #expect(events == [true])
        monitor.setVisible(.main, true)
        try await Task.sleep(for: .milliseconds(220))
        #expect(monitor.mainVisible)

        // 超过宽限期仍被遮挡则自动暂停以省电。
        monitor.setVisible(.main, false)
        try await waitUntil(timeout: .seconds(2)) { !monitor.mainVisible }
        #expect(!monitor.mainVisible)
        #expect(monitor.isMainWindowOpen)

        // 真正关闭主窗口时立即隐藏 Dock 图标并停止采样；重复关闭幂等不重复回调。
        monitor.setVisible(.main, true)
        monitor.mainWindowDidClose()
        monitor.mainWindowDidClose()
        #expect(!monitor.isMainWindowOpen)
        #expect(!monitor.mainVisible)
        #expect(events == [true, false])

        // 重新打开主窗口恢复 Dock 图标，且不常驻 .moveToActiveSpace 以保留桌面 Z 序。
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled],
            backing: .buffered, defer: true)
        window.collectionBehavior.insert(.moveToActiveSpace)
        monitor.mainWindowDidOpen(window)
        #expect(monitor.isMainWindowOpen)
        #expect(events == [true, false, true])
        #expect(!window.collectionBehavior.contains(.moveToActiveSpace))

        // 主窗口打开时 ⌘F 请求会递增焦点令牌；关闭后不触发。
        let beforeToken = monitor.searchFocusToken
        monitor.requestSearchFocus()
        #expect(monitor.searchFocusToken == beforeToken + 1)
        monitor.mainWindowDidClose()
        monitor.requestSearchFocus()
        #expect(monitor.searchFocusToken == beforeToken + 1)
    }

    @MainActor @Test func screenSleepPausesAllPollingAndResumesWithoutClearingRows() async throws {
        let center = NotificationCenter()
        let monitor = Monitor(mainOcclusionGrace: .zero, workspaceNotificationCenter: center)
        defer { monitor.setSleeping(true) }
        monitor.setVisible(.main, true)
        try await waitUntil { monitor.snapshot.cpu != nil && !monitor.snapshot.rows.isEmpty }
        let savedRowCount = monitor.snapshot.rows.count
        #expect(monitor.isStatusPollingActive)
        #expect(monitor.isPollingActive)

        // 通过真实通知中心触发熄屏/亮屏与休眠/唤醒回调，验证通知绑定与零唤醒暂停逻辑。
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(monitor.isScreenAsleep)
        #expect(!monitor.isStatusPollingActive)
        #expect(!monitor.isPollingActive)
        #expect(!monitor.mainVisible)
        #expect(monitor.snapshot.rows.count == savedRowCount)

        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(!monitor.isScreenAsleep)
        #expect(monitor.isStatusPollingActive)
        #expect(monitor.isPollingActive)
        #expect(monitor.mainVisible)

        // 若处于整机休眠中，仅亮屏事件不会提前重启轮询。
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(monitor.isSleeping)
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(!monitor.isStatusPollingActive)
        #expect(!monitor.isPollingActive)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!monitor.isSleeping)
        #expect(monitor.isStatusPollingActive)

        // 验证常驻省电节拍策略四档参数：首帧快速出数、可见适度合并、常驻宽松合并、低电量降频至 2s。
        let firstCadence = Monitor.statusPollingCadence(first: true, uiVisible: false, lowPowerMode: true)
        #expect(firstCadence.interval == .seconds(1) && firstCadence.tolerance == .milliseconds(20))
        let visibleCadence = Monitor.statusPollingCadence(first: false, uiVisible: true, lowPowerMode: true)
        #expect(visibleCadence.interval == .seconds(1) && visibleCadence.tolerance == .milliseconds(250))
        let idleCadence = Monitor.statusPollingCadence(first: false, uiVisible: false, lowPowerMode: false)
        #expect(idleCadence.interval == .seconds(1) && idleCadence.tolerance == .milliseconds(350))
        let lowPowerCadence = Monitor.statusPollingCadence(first: false, uiVisible: false, lowPowerMode: true)
        #expect(lowPowerCadence.interval == .seconds(2) && lowPowerCadence.tolerance == .milliseconds(600))

        // 验证 DashboardSection 属性与 selectSection(.cpu) / markProcessTerminated 全路径。
        #expect(DashboardSection.allCases.allSatisfy { $0.id == $0 && !$0.symbol.isEmpty })
        monitor.selectSection(.memory)
        monitor.selectSection(.cpu)
        #expect(monitor.section == .cpu && monitor.order.column == .cpu)
        let dummy = row(777, 10, 100)
        monitor.apply(Snapshot(rows: [dummy]))
        monitor.selection = dummy.id
        monitor.markProcessTerminated(pid: 777, expectedStartMicros: nil, message: "已结束")
        #expect(monitor.snapshot.rows.isEmpty && monitor.selection == nil)
    }

    @MainActor @Test func sleepNotifiesPollingStoppedSoWatchdogResumesBackgroundPollingOnWake() async throws {
        let fm = FileManager.default
        let tempFile = fm.temporaryDirectory.appendingPathComponent("mactask-wd-sleep-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: tempFile) }

        let monitor = Monitor(mainOcclusionGrace: .zero)
        let watchdog = CPUWatchdogController(storageURL: tempFile, currentPID: 999)
        defer {
            monitor.setSleeping(true)
            watchdog.setSleeping(true)
        }
        watchdog.addOrUpdateRule(
            CPUWatchdogRule(
                name: "Demo", targetKind: .application, appBundlePath: "/Applications/Demo.app",
                checkIntervalSeconds: 2)
        )
        watchdog.attach(to: monitor)

        // 主窗口打开时由 Monitor 驱动快照，Watchdog 无需重复后台巡检。
        monitor.setVisible(.main, true)
        #expect(monitor.isPollingActive)
        #expect(!watchdog.isBackgroundPolling)

        // 整机休眠时必须通知 onPollingStateChange(false)；若休眠期间主窗口隐藏，唤醒后 Watchdog 必须恢复后台巡检。
        var pollingEvents: [Bool] = []
        let originalCallback = monitor.onPollingStateChange
        monitor.onPollingStateChange = { active in
            pollingEvents.append(active)
            originalCallback?(active)
        }

        monitor.setSleeping(true)
        #expect(pollingEvents == [false])
        monitor.setVisible(.main, false)
        monitor.setSleeping(false)
        #expect(!monitor.isPollingActive)
        #expect(watchdog.isBackgroundPolling)
    }

    @Test func darwinSysctlRetriesOnENOMEMAndFailsFastOnOtherErrors() throws {
        let procStride = MemoryLayout<kinfo_proc>.stride

        // 1. 进程表读取在连续两次 ENOMEM 后应逐轮扩大缓冲区余量并最终成功。
        var procFillAttempts = 0
        var observedCapacities: [Int] = []
        let procs = try DarwinSysctl.readProcessList(maxAttempts: 4) { _, buffer, size in
            if buffer == nil {
                size = procStride * 2
                return 0
            }
            procFillAttempts += 1
            observedCapacities.append(size)
            if procFillAttempts < 3 {
                return ENOMEM
            }
            var sample = kinfo_proc()
            sample.kp_proc.p_pid = 4242
            withUnsafeBytes(of: &sample) { src in
                buffer?.copyMemory(from: src.baseAddress!, byteCount: procStride)
            }
            size = procStride
            return 0
        }
        #expect(procFillAttempts == 3)
        #expect(observedCapacities.count == 3)
        #expect(observedCapacities[1] > observedCapacities[0])
        #expect(observedCapacities[2] > observedCapacities[1])
        #expect(procs.count == 1 && procs[0].kp_proc.p_pid == 4242)

        // 2. 重试耗尽应抛出 ENOMEM，非 ENOMEM（如 EPERM）应立即失败不重试。
        var exhaustedCalls = 0
        do {
            _ = try DarwinSysctl.readProcessList(maxAttempts: 2) { _, buffer, size in
                if buffer == nil {
                    size = procStride
                    return 0
                }
                exhaustedCalls += 1
                return ENOMEM
            }
            Issue.record("expected ENOMEM after exhausting retries")
        } catch let err as NSError {
            #expect(err.domain == NSPOSIXErrorDomain && err.code == Int(ENOMEM))
            #expect(exhaustedCalls == 2)
        }

        var permCalls = 0
        do {
            _ = try DarwinSysctl.readProcessList(maxAttempts: 5) { _, buffer, size in
                if buffer == nil {
                    size = procStride
                    return 0
                }
                permCalls += 1
                return EPERM
            }
            Issue.record("expected EPERM without retrying")
        } catch let err as NSError {
            #expect(err.domain == NSPOSIXErrorDomain && err.code == Int(EPERM))
            #expect(permCalls == 1)
        }

        // 3. 通用字节缓冲区读取（用于 NET_RT_IFLIST2）同样应重试 ENOMEM 并精确裁剪长度。
        var bufAttempts = 0
        let payload: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        let bytes = try DarwinSysctl.readVariableBuffer(
            mib: [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], extraBytes: 16, maxAttempts: 3
        ) { _, buffer, size in
            if buffer == nil {
                size = payload.count
                return 0
            }
            bufAttempts += 1
            if bufAttempts == 1 { return ENOMEM }
            payload.withUnsafeBytes { src in
                buffer?.copyMemory(from: src.baseAddress!, byteCount: payload.count)
            }
            size = payload.count
            return 0
        }
        #expect(bufAttempts == 2)
        #expect(bytes == payload)

        // 4. 真实内核烟雾测试：应能读到当前测试进程 PID。
        let live = try DarwinSysctl.readProcessList()
        #expect(live.contains { $0.kp_proc.p_pid == getpid() })
    }

    @MainActor @Test func mainWindowActivationWindowObserverAndMemoryReclaimFreeze() async throws {
        _ = NSApplication.shared
        let center = NotificationCenter()
        let monitor = Monitor(mainOcclusionGrace: .zero, workspaceNotificationCenter: center)
        defer { monitor.setSleeping(true) }

        var dockEvents: [Bool] = []
        var openCalls = 0
        monitor.onDockVisibilityChange = { dockEvents.append($0) }
        monitor.openMainWindow = { openCalls += 1 }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
            backing: .buffered, defer: true)
        monitor.mainWindow = window
        monitor.showMainWindow()
        #expect(monitor.isMainWindowOpen)
        #expect(openCalls == 1)
        #expect(dockEvents == [true])
        // 等待 showMainWindow 内 DispatchQueue.main.async 下一轮 RunLoop 补激活完成并清理行为标记。
        try await waitUntil(timeout: .seconds(2)) {
            !window.collectionBehavior.contains(.moveToActiveSpace)
        }
        #expect(!window.collectionBehavior.contains(.moveToActiveSpace))

        // WindowObserver.View 挂入窗口后应响应遮挡状态变化与关闭通知，并在移出窗口后解绑。
        let observerView = WindowObserver.View()
        var visibilityCallbacks: [Bool] = []
        var closeCount = 0
        observerView.changed = { _, visible in visibilityCallbacks.append(visible) }
        observerView.closed = { closeCount += 1 }
        window.contentView?.addSubview(observerView)
        #expect(visibilityCallbacks.count == 1)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(visibilityCallbacks.count == 2)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        #expect(closeCount == 1)
        observerView.removeFromSuperview()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        #expect(closeCount == 1)

        // 内存回收期间 apply() 应冻结旧内存读数与进程列表，防止回收瞬时抖动污染 UI。
        let originalRow = ProcessRow(id: ProcessID(pid: 10, start: 1), name: "Keep", cpu: 5, memory: 2048)
        let baseline = Snapshot(
            timestamp: Date(), cpu: 10, memory: Capacity(used: 100, total: 1000), rows: [originalRow])
        monitor.apply(baseline)
        monitor.setMemoryReclaimActive(true)
        let noisyRow = ProcessRow(id: ProcessID(pid: 99, start: 2), name: "Spike", cpu: 99, memory: 9999)
        let duringReclaim = Snapshot(
            timestamp: Date(), cpu: 25, memory: Capacity(used: 950, total: 1000), rows: [noisyRow])
        monitor.apply(duringReclaim)
        #expect(monitor.snapshot.memory?.used == baseline.memory?.used)
        #expect(monitor.snapshot.rows == [originalRow])
        #expect(monitor.snapshot.cpu == 25)
        let reclaimed = Capacity(used: 80, total: 1000)
        monitor.applyReclaimedMemory(reclaimed)
        #expect(!monitor.isReclaimingMemory)
        #expect(monitor.snapshot.memory?.used == reclaimed.used)
        monitor.apply(duringReclaim)
        #expect(monitor.snapshot.memory?.used == duringReclaim.memory?.used)
        #expect(monitor.snapshot.rows == [noisyRow])
    }

    @MainActor @Test func surfaceScopedSnapshotsAndStatusIsolateHiddenViews() {
        let monitor = Monitor(mainOcclusionGrace: .zero)
        defer { monitor.setSleeping(true) }

        let rowA = row(101, 12.5, 4096)
        let snap1 = Snapshot(
            timestamp: Date(timeIntervalSince1970: 1_000),
            cpu: 12.5,
            memory: Capacity(used: 400, total: 1000),
            rows: [rowA]
        )
        // 主窗口与弹窗均不可见时，写入 snapshot 不应推动 mainSnapshot 或 panelSnapshot 更新。
        monitor.apply(snap1)
        #expect(monitor.snapshot.cpu == 12.5)
        #expect(monitor.mainSnapshot.cpu == nil)
        #expect(monitor.panelSnapshot.cpu == nil)
        #expect(!monitor.mainVisible && !monitor.panelVisible)

        // 仅打开弹窗时，立即同步最新快照到 panelSnapshot，而隐藏的主窗口 mainSnapshot 保持冻结。
        monitor.setVisible(.panel, true)
        #expect(monitor.panelVisible && !monitor.mainVisible)
        #expect(monitor.panelSnapshot.cpu == 12.5)
        #expect(monitor.mainSnapshot.cpu == nil)

        let rowB = row(202, 24.0, 8192)
        let snap2 = Snapshot(
            timestamp: Date(timeIntervalSince1970: 1_002),
            cpu: 24.0,
            memory: Capacity(used: 500, total: 1000),
            rows: [rowB, rowA]
        )
        monitor.apply(snap2)
        #expect(monitor.panelSnapshot.cpu == 24.0)
        #expect(monitor.mainSnapshot.cpu == nil)

        // 内存回收与终止进程写回同样仅同步至当前可见面。
        monitor.applyReclaimedMemory(Capacity(used: 420, total: 1000))
        #expect(monitor.panelSnapshot.memory?.used == 420)
        #expect(monitor.mainSnapshot.memory == nil)
        monitor.markProcessTerminated(pid: 202, expectedStartMicros: 1, message: "已结束")
        #expect(monitor.panelSnapshot.rows.map(\.id.pid) == [101])
        #expect(monitor.mainSnapshot.rows.isEmpty)

        // 收起弹窗后，后续快照不再更新已缓存的 panelSnapshot；打开主窗口时立刻同步最新快照。
        monitor.setVisible(.panel, false)
        #expect(!monitor.panelVisible)
        let snap3 = Snapshot(
            timestamp: Date(timeIntervalSince1970: 1_004),
            cpu: 35.0,
            memory: Capacity(used: 600, total: 1000),
            rows: [rowB]
        )
        monitor.apply(snap3)
        #expect(monitor.panelSnapshot.cpu == 24.0)

        monitor.setVisible(.main, true)
        #expect(monitor.mainVisible)
        #expect(monitor.mainSnapshot.cpu == 35.0)
        #expect(monitor.panelSnapshot.cpu == 24.0)

        // 整机休眠时所有界面的快照与状态通道全部清零，不残留陈旧读数。
        monitor.setSleeping(true)
        #expect(monitor.mainSnapshot.timestamp == nil && monitor.mainSnapshot.rows.isEmpty)
        #expect(monitor.panelSnapshot.timestamp == nil && monitor.panelSnapshot.rows.isEmpty)
        #expect(monitor.mainStatus.cpu == nil && monitor.panelStatus.cpu == nil)
    }

    @Test func processRusagePermissionPrecheckByUID() {
        var entry = kinfo_proc()
        entry.kp_eproc.e_ucred.cr_uid = 501
        entry.kp_eproc.e_pcred.p_ruid = 502
        entry.kp_eproc.e_pcred.p_svuid = 503

        // root (0) 可查询全部进程。
        #expect(SystemSampler.canQueryProcessRusage(entry: entry, effectiveUID: 0))
        // 非 root 仅允许匹配 cr_uid / p_ruid / p_svuid 任一身份的进程。
        #expect(SystemSampler.canQueryProcessRusage(entry: entry, effectiveUID: 501))
        #expect(SystemSampler.canQueryProcessRusage(entry: entry, effectiveUID: 502))
        #expect(SystemSampler.canQueryProcessRusage(entry: entry, effectiveUID: 503))
        #expect(!SystemSampler.canQueryProcessRusage(entry: entry, effectiveUID: 504))
    }
}
