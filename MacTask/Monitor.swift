import AppKit
import SwiftUI
import os

enum DashboardSection: String, CaseIterable, Identifiable, Equatable, Sendable {
    case cpu = "CPU"
    case memory = "内存"
    case energy = "能耗"
    case storage = "存储"
    case network = "实时网速"
    case watchdog = "CPU 守护"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .cpu: "cpu.fill"
        case .memory: "memorychip.fill"
        case .energy: "bolt.fill"
        case .storage: "internaldrive.fill"
        case .network: "arrow.up.arrow.down"
        case .watchdog: "shield.lefthalf.filled"
        }
    }

    var isProcessList: Bool {
        self == .cpu || self == .memory
    }

    var supportsProcessSelection: Bool {
        self == .cpu || self == .memory || self == .energy
    }
}

struct CPUPoint {
    let date: Date
    let value: Double
}

@MainActor
@Observable
final class Monitor: NSObject {
    enum Surface { case main, panel }

    private(set) var snapshot = Snapshot()
    private(set) var status = StatusReading()
    // 按可见界面隔离的高频快照与状态通道：主窗口或下拉面板隐藏时不写入，避免不可见 SwiftUI 视图树持续重算。
    private(set) var mainSnapshot = Snapshot()
    private(set) var mainStatus = StatusReading()
    private(set) var panelSnapshot = Snapshot()
    private(set) var panelStatus = StatusReading()
    private(set) var history: [CPUPoint] = []
    private(set) var energyHistory: [CPUPoint] = []
    var query = ""
    var order = ProcessOrder()
    var energyOrder = EnergyOrder()
    var section: DashboardSection = .cpu
    var selection: ProcessID?
    var reveal: ProcessID?
    var notice: String?
    weak var mainWindow: NSWindow?
    private(set) var isMainWindowOpen = false
    private(set) var mainVisible = false
    private(set) var panelVisible = false
    private(set) var isReclaimingMemory = false
    private(set) var searchFocusToken = 0
    var openMainWindow: (() -> Void)?
    var onStatusChange: ((StatusReading) -> Void)?
    var onDockVisibilityChange: ((Bool) -> Void)?
    var onSnapshotUpdate: ((Snapshot) -> Void)?
    var onPollingStateChange: ((Bool) -> Void)?
    var onSleepStateChange: ((Bool) -> Void)?
    private let sampler = SystemSampler()
    private let mainOcclusionGrace: Duration
    private let workspaceNotificationCenter: NotificationCenter
    private let visibleSurfaceFlag = OSAllocatedUnfairLock(initialState: false)
    private var visible: Set<Surface> = []
    private var sleeping = false
    private var screenAsleep = false
    @ObservationIgnored private var pollingGeneration: UInt64 = 0
    @ObservationIgnored private var statusGeneration: UInt64 = 0
    @ObservationIgnored nonisolated(unsafe) private var polling: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var mainHideTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var statusPolling: Task<Void, Never>?
    @ObservationIgnored private var pendingSleepReset: Task<Void, Never>?

    private var isPowerPaused: Bool { sleeping || screenAsleep }
    var isPollingActive: Bool { polling != nil && !isPowerPaused }
    var isStatusPollingActive: Bool { statusPolling != nil && !isPowerPaused }
    var isSleeping: Bool { sleeping }
    var isScreenAsleep: Bool { screenAsleep }

    init(
        mainOcclusionGrace: Duration = .seconds(15),
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.mainOcclusionGrace = mainOcclusionGrace
        self.workspaceNotificationCenter = workspaceNotificationCenter
        super.init()
        workspaceNotificationCenter.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspaceNotificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspaceNotificationCenter.addObserver(
            self, selector: #selector(screenDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspaceNotificationCenter.addObserver(
            self, selector: #selector(screenDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        startStatusPolling()
    }

    deinit {
        workspaceNotificationCenter.removeObserver(self)
        mainHideTask?.cancel()
        polling?.cancel()
        statusPolling?.cancel()
    }

    @objc private func willSleep() { setSleeping(true) }
    @objc private func didWake() { setSleeping(false) }
    @objc private func screenDidSleep() { setScreenAsleep(true) }
    @objc private func screenDidWake() { setScreenAsleep(false) }

    func setVisible(_ surface: Surface, _ shown: Bool) {
        if surface == .main {
            if shown {
                mainHideTask?.cancel()
                mainHideTask = nil
                visible.insert(.main)
            } else if !isMainWindowOpen || isPowerPaused || mainOcclusionGrace == .zero {
                mainHideTask?.cancel()
                mainHideTask = nil
                visible.remove(.main)
            } else {
                // 主窗口仍开着、仅被全屏或其他窗口临时遮挡时延后 15 秒再暂停采样，短时切屏回来无缝衔接。
                if mainHideTask == nil, visible.contains(.main) {
                    let grace = mainOcclusionGrace
                    mainHideTask = Task { @MainActor [weak self] in
                        do {
                            try await Task.sleep(for: grace)
                        } catch {
                            return
                        }
                        guard let self else { return }
                        self.mainHideTask = nil
                        self.visible.remove(.main)
                        self.syncVisibleState()
                        self.updatePolling()
                    }
                }
                return
            }
        } else if shown {
            visible.insert(surface)
        } else {
            visible.remove(surface)
        }
        syncVisibleState()
        updatePolling()
    }

    private func syncVisibleState() {
        let hasVisible = !visible.isEmpty
        visibleSurfaceFlag.withLock { $0 = hasVisible }
        let nextMainVisible = visible.contains(.main) && !isPowerPaused
        let nextPanelVisible = visible.contains(.panel) && !isPowerPaused
        let mainBecameVisible = nextMainVisible && !mainVisible
        let panelBecameVisible = nextPanelVisible && !panelVisible
        mainVisible = nextMainVisible
        panelVisible = nextPanelVisible
        if mainBecameVisible {
            mainSnapshot = snapshot
            if mainStatus.displayKey != status.displayKey {
                mainStatus = status
            }
        }
        if panelBecameVisible {
            panelSnapshot = snapshot
            if panelStatus.displayKey != status.displayKey {
                panelStatus = status
            }
        }
    }

    private func publishSnapshot() {
        if mainVisible { mainSnapshot = snapshot }
        if panelVisible { panelSnapshot = snapshot }
    }

    private func stopPolling() {
        pollingGeneration &+= 1
        let wasActive = polling != nil
        polling?.cancel()
        polling = nil
        if wasActive { onPollingStateChange?(false) }
    }

    private func stopStatusPolling() {
        statusGeneration &+= 1
        statusPolling?.cancel()
        statusPolling = nil
    }

    func setScreenAsleep(_ value: Bool) {
        guard screenAsleep != value else { return }
        screenAsleep = value
        if screenAsleep {
            mainHideTask?.cancel()
            mainHideTask = nil
            stopStatusPolling()
            stopPolling()
        } else if !sleeping {
            startStatusPolling()
        }
        syncVisibleState()
        updatePolling()
    }

    func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        if sleeping {
            mainHideTask?.cancel()
            mainHideTask = nil
            stopStatusPolling()
            stopPolling()
            snapshot = Snapshot()
            mainSnapshot = Snapshot()
            panelSnapshot = Snapshot()
            history = []
            energyHistory = []
            updateStatus(StatusReading())
            mainStatus = StatusReading()
            panelStatus = StatusReading()
            pendingSleepReset = Task.detached(priority: .utility) { [sampler] in
                await sampler.handleSystemSleep()
            }
        } else if !screenAsleep {
            startStatusPolling()
        }
        syncVisibleState()
        onSleepStateChange?(sleeping)
        updatePolling()
    }

    func mainWindowDidOpen(_ window: NSWindow?) {
        if let window {
            mainWindow = window
            // 不常驻 .moveToActiveSpace，避免从全屏切回桌面时 macOS 丢失原窗口 Z 序把它压到其他窗口后面。
            window.collectionBehavior.remove(.moveToActiveSpace)
        }
        guard !isMainWindowOpen else { return }
        isMainWindowOpen = true
        onDockVisibilityChange?(true)
    }

    func mainWindowDidClose() {
        let wasOpen = isMainWindowOpen
        isMainWindowOpen = false
        setVisible(.main, false)
        guard wasOpen else { return }
        onDockVisibilityChange?(false)
    }

    func showMainWindow() {
        isMainWindowOpen = true
        onDockVisibilityChange?(true)
        if let openMainWindow {
            openMainWindow()
        }
        let movedAcrossSpace: Bool
        if let window = mainWindow, !window.isOnActiveSpace {
            window.collectionBehavior.insert(.moveToActiveSpace)
            movedAcrossSpace = true
        } else {
            movedAcrossSpace = false
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        // 从 .accessory 切回 .regular 时补一次下一轮 RunLoop 激活；跨桌面唤起后及时移除 .moveToActiveSpace 保留桌面 Z 序。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMainWindowOpen else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.mainWindow?.makeKeyAndOrderFront(nil)
            if movedAcrossSpace {
                self.mainWindow?.collectionBehavior.remove(.moveToActiveSpace)
            }
        }
    }

    private func updateStatus(_ reading: StatusReading) {
        guard reading.displayKey != status.displayKey else { return }
        status = reading
        if mainVisible { mainStatus = reading }
        if panelVisible { panelStatus = reading }
        onStatusChange?(reading)
    }

    nonisolated static func statusPollingCadence(
        first: Bool,
        uiVisible: Bool,
        lowPowerMode: Bool
    ) -> (interval: Duration, tolerance: Duration) {
        if first {
            return (.seconds(1), .milliseconds(20))
        }
        if uiVisible {
            return (.seconds(1), .milliseconds(250))
        }
        if lowPowerMode {
            return (.seconds(2), .milliseconds(600))
        }
        return (.seconds(1), .milliseconds(350))
    }

    private func startStatusPolling() {
        guard statusPolling == nil, !isPowerPaused else { return }
        statusGeneration &+= 1
        let generation = statusGeneration
        let sleepReset = pendingSleepReset
        let initialKey = status.displayKey
        statusPolling = Task.detached(priority: .utility) { [weak self, sampler, visibleSurfaceFlag] in
            if let sleepReset {
                await sleepReset.value
            }
            var first = true
            var lastPublishedKey = initialKey
            while !Task.isCancelled, self != nil {
                let reading = await sampler.status(reset: first)
                guard !Task.isCancelled else { return }
                let key = reading.displayKey
                if key != lastPublishedKey {
                    lastPublishedKey = key
                    await MainActor.run { [weak self] in
                        guard let self, self.statusGeneration == generation, !self.isPowerPaused else { return }
                        self.updateStatus(reading)
                    }
                }
                let uiVisible = visibleSurfaceFlag.withLock { $0 }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                // 稳态常驻放入能效核并放宽 Timer Coalescing 容差，低电量且无窗口时降频至 2 秒减少 CPU 唤醒。
                let cadence = Monitor.statusPollingCadence(
                    first: first, uiVisible: uiVisible, lowPowerMode: lowPower)
                first = false
                do {
                    try await Task.sleep(for: cadence.interval, tolerance: cadence.tolerance)
                } catch is CancellationError {
                    return
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.statusGeneration == generation else { return }
                        self.notice = error.localizedDescription
                    }
                    return
                }
            }
        }
    }

    private func updatePolling() {
        guard !visible.isEmpty, !isPowerPaused else {
            stopPolling()
            return
        }
        guard polling == nil else { return }
        pollingGeneration &+= 1
        let generation = pollingGeneration
        let sleepReset = pendingSleepReset
        let preserveExistingRows = !snapshot.rows.isEmpty
        if !preserveExistingRows {
            snapshot = Snapshot()
            publishSnapshot()
            history = []
            energyHistory = []
        }
        polling = Task.detached(priority: .utility) { [weak self, sampler] in
            if let sleepReset {
                await sleepReset.value
            }
            var first = true
            while !Task.isCancelled, self != nil {
                let next = await sampler.sample(reset: first)
                guard !Task.isCancelled else { return }
                let isFirstFrame = first
                await MainActor.run { [weak self] in
                    guard let self, self.pollingGeneration == generation, !self.isPowerPaused else { return }
                    if isFirstFrame && preserveExistingRows && next.processError == nil {
                        // 长时间遮挡或熄屏恢复首帧仅重建 CPU 基线，保留旧列表避免空白闪屏和排序跳动。
                        self.applyWarmup(next)
                    } else {
                        self.apply(next)
                    }
                }
                // 已有历史列表复用重开时直接按稳态 2 秒节拍，避免 1 秒内连跑两次全量采样抬高开窗首帧自身 CPU。
                let fastWarmup = first && !preserveExistingRows
                do {
                    try await Task.sleep(
                        for: .seconds(fastWarmup ? 1 : 2), tolerance: .milliseconds(fastWarmup ? 20 : 400))
                } catch is CancellationError {
                    return
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.pollingGeneration == generation else { return }
                        self.notice = error.localizedDescription
                        self.stopPolling()
                    }
                    return
                }
                first = false
            }
        }
        onPollingStateChange?(true)
    }

    private func applyWarmup(_ next: Snapshot) {
        if !isReclaimingMemory {
            snapshot.memory = next.memory ?? snapshot.memory
        }
        snapshot.disk = next.disk ?? snapshot.disk
        snapshot.energy = next.energy ?? snapshot.energy
        snapshot.warnings = next.warnings
        snapshot.timestamp = next.timestamp
        publishSnapshot()
    }

    func apply(_ next: Snapshot) {
        if isReclaimingMemory {
            // 内存回收期间临时缓冲会短暂拉高本进程占用，冻结内存数字与进程列表避免误报抖动。
            var stabilized = next
            stabilized.memory = snapshot.memory ?? next.memory
            stabilized.rows = snapshot.rows.isEmpty ? next.rows : snapshot.rows
            snapshot = stabilized
        } else {
            snapshot = next
        }
        publishSnapshot()
        if let time = next.timestamp, let cpu = next.cpu {
            if let last = history.last, !(0...5).contains(time.timeIntervalSince(last.date)) {
                history.removeAll()
            }
            history.removeAll { time.timeIntervalSince($0.date) > 60 }
            history.append(CPUPoint(date: time, value: cpu))
        } else {
            history.removeAll()
        }
        if let time = next.timestamp, let watts = next.energy?.systemPowerWatts {
            if let last = energyHistory.last, !(0...5).contains(time.timeIntervalSince(last.date)) {
                energyHistory.removeAll()
            }
            energyHistory.removeAll { time.timeIntervalSince($0.date) > 60 }
            energyHistory.append(CPUPoint(date: time, value: watts))
        } else if next.timestamp == nil {
            energyHistory.removeAll()
        }

        if !isReclaimingMemory, let selection, next.processError == nil,
            !next.rows.contains(where: { $0.id == selection })
        {
            self.selection = nil
            reveal = nil
            notice = "所选进程已退出"
        }
        onSnapshotUpdate?(snapshot)
    }

    func setMemoryReclaimActive(_ active: Bool) {
        isReclaimingMemory = active
    }

    func applyReclaimedMemory(_ capacity: Capacity?) {
        isReclaimingMemory = false
        if let capacity {
            snapshot.memory = capacity
            publishSnapshot()
        }
    }

    func requestSearchFocus() {
        guard isMainWindowOpen || mainWindow?.isVisible == true else { return }
        searchFocusToken &+= 1
    }

    func selectSection(_ next: DashboardSection) {
        section = next
        switch next {
        case .cpu:
            order = ProcessOrder()
        case .memory:
            order = ProcessOrder(column: .memory)
        case .energy:
            energyOrder = EnergyOrder()
        case .storage, .network, .watchdog:
            break
        }
    }

    func locate(_ row: ProcessRow, preferEnergy: Bool = false, energyColumn: EnergyColumn = .cycle) {
        guard let current = snapshot.rows.first(where: { $0.id == row.id }) else {
            notice = snapshot.processError ?? "该进程已退出"
            return
        }
        if preferEnergy {
            section = .energy
            energyOrder = EnergyOrder(column: energyColumn)
        } else if !section.isProcessList {
            section = .cpu
        }
        if !current.matches(query.trimmingCharacters(in: .whitespacesAndNewlines)) { query = "" }
        notice = nil
        selection = row.id
        reveal = row.id
    }

    func locate(pid: Int32) {
        guard let current = snapshot.rows.first(where: { $0.id.pid == pid }) else {
            notice = snapshot.processError ?? "该进程已退出"
            return
        }
        locate(current)
    }

    func markProcessTerminated(pid: Int32, expectedStartMicros: Int64?, message: String) {
        let matches: (ProcessRow) -> Bool = { row in
            guard row.id.pid == pid else { return false }
            if let expectedStartMicros { return row.id.start == expectedStartMicros }
            return true
        }
        snapshot.rows.removeAll(where: matches)
        publishSnapshot()
        if let selection, selection.pid == pid,
            expectedStartMicros == nil || selection.start == expectedStartMicros
        {
            self.selection = nil
            reveal = nil
        }
        notice = message
    }
}

// SwiftUI 会保留已收起的菜单栏窗口，监听实际可见性才能及时停止进程采样。
struct WindowObserver: NSViewRepresentable {
    let surface: Monitor.Surface
    let monitor: Monitor

    func makeNSView(context: Context) -> View {
        let view = View()
        view.changed = { window, visible in
            if surface == .main, let window {
                monitor.mainWindow = window
                if visible {
                    monitor.mainWindowDidOpen(window)
                }
            }
            monitor.setVisible(surface, visible)
        }
        view.closed = {
            if surface == .main {
                monitor.mainWindowDidClose()
            } else {
                monitor.setVisible(surface, false)
            }
        }
        return view
    }

    func updateNSView(_ nsView: View, context: Context) {}

    final class View: NSView {
        var changed: ((NSWindow?, Bool) -> Void)?
        var closed: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                center.addObserver(
                    self, selector: #selector(syncVisibility),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
                center.addObserver(
                    self, selector: #selector(closing),
                    name: NSWindow.willCloseNotification, object: window)
            }
            syncVisibility()
        }

        @objc private func syncVisibility() {
            changed?(window, window?.occlusionState.contains(.visible) == true)
        }

        @objc private func closing() {
            closed?()
        }
    }
}
