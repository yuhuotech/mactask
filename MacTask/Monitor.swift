import AppKit
import SwiftUI

enum DashboardSection: String, CaseIterable, Identifiable, Equatable, Sendable {
    case cpu = "CPU"
    case memory = "内存"
    case storage = "存储"
    case network = "实时网速"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .cpu: "cpu.fill"
        case .memory: "memorychip.fill"
        case .storage: "internaldrive.fill"
        case .network: "arrow.up.arrow.down"
        }
    }

    var isProcessList: Bool {
        self == .cpu || self == .memory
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
    private(set) var history: [CPUPoint] = []
    var query = ""
    var order = ProcessOrder()
    var section: DashboardSection = .cpu
    var selection: ProcessID?
    var reveal: ProcessID?
    var notice: String?
    weak var mainWindow: NSWindow?
    private(set) var isMainWindowOpen = false
    private(set) var mainVisible = false
    var openMainWindow: (() -> Void)?
    var onStatusChange: ((StatusReading) -> Void)?
    var onDockVisibilityChange: ((Bool) -> Void)?
    private let sampler = SystemSampler()
    private var visible: Set<Surface> = []
    private var sleeping = false
    private var polling: Task<Void, Never>?
    private var statusPolling: Task<Void, Never>?

    override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        startStatusPolling()
    }

    @objc private func willSleep() { setSleeping(true) }
    @objc private func didWake() { setSleeping(false) }

    func setVisible(_ surface: Surface, _ shown: Bool) {
        if shown {
            visible.insert(surface)
        } else {
            visible.remove(surface)
        }
        mainVisible = visible.contains(.main) && !sleeping
        updatePolling()
    }

    func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        mainVisible = visible.contains(.main) && !sleeping
        if sleeping {
            statusPolling?.cancel()
            statusPolling = nil
            updateStatus(StatusReading())
        } else {
            startStatusPolling()
        }
        updatePolling()
    }

    func mainWindowDidOpen(_ window: NSWindow?) {
        if let window {
            mainWindow = window
            window.collectionBehavior.insert(.moveToActiveSpace)
        }
        guard !isMainWindowOpen else { return }
        isMainWindowOpen = true
        onDockVisibilityChange?(true)
    }

    func mainWindowDidClose() {
        setVisible(.main, false)
        guard isMainWindowOpen else { return }
        isMainWindowOpen = false
        onDockVisibilityChange?(false)
    }

    func showMainWindow() {
        isMainWindowOpen = true
        onDockVisibilityChange?(true)
        if let openMainWindow {
            openMainWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        // 从 .accessory 切回 .regular 时补一次下一轮 RunLoop 激活，确保主窗口稳定置顶。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMainWindowOpen else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private func updateStatus(_ reading: StatusReading) {
        guard reading.displayKey != status.displayKey else { return }
        status = reading
        onStatusChange?(reading)
    }

    private func startStatusPolling() {
        statusPolling = Task { [weak self, sampler] in
            var first = true
            while !Task.isCancelled, self != nil {
                let reading = await sampler.status(reset: first)
                guard !Task.isCancelled else { return }
                self?.updateStatus(reading)
                let waitTolerance: Duration = first ? .milliseconds(20) : .milliseconds(100)
                first = false
                do {
                    try await Task.sleep(for: .seconds(1), tolerance: waitTolerance)
                } catch is CancellationError {
                    return
                } catch {
                    self?.notice = error.localizedDescription
                    return
                }
            }
        }
    }

    private func updatePolling() {
        guard !visible.isEmpty, !sleeping else {
            polling?.cancel()
            polling = nil
            return
        }
        guard polling == nil else { return }
        snapshot = Snapshot()
        history = []
        polling = Task {
            var first = true
            while !Task.isCancelled {
                let next = await sampler.sample(reset: first)
                guard !Task.isCancelled else { return }
                apply(next)
                do {
                    try await Task.sleep(for: .seconds(first ? 1 : 2), tolerance: .milliseconds(first ? 20 : 200))
                } catch is CancellationError {
                    return
                } catch {
                    notice = error.localizedDescription
                    polling = nil
                    return
                }
                first = false
            }
        }
    }

    func apply(_ next: Snapshot) {
        snapshot = next
        if let time = next.timestamp, let cpu = next.cpu {
            if let last = history.last, !(0...5).contains(time.timeIntervalSince(last.date)) {
                history.removeAll()
            }
            history.removeAll { time.timeIntervalSince($0.date) > 60 }
            history.append(CPUPoint(date: time, value: cpu))
        } else {
            history.removeAll()
        }

        if let selection, next.processError == nil, !next.rows.contains(where: { $0.id == selection }) {
            self.selection = nil
            reveal = nil
            notice = "所选进程已退出"
        }
    }

    func selectSection(_ next: DashboardSection) {
        section = next
        switch next {
        case .cpu:
            order = ProcessOrder()
        case .memory:
            order = ProcessOrder(column: .memory)
        case .storage, .network:
            break
        }
    }

    func locate(_ row: ProcessRow) {
        guard let current = snapshot.rows.first(where: { $0.id == row.id }) else {
            notice = snapshot.processError ?? "该进程已退出"
            return
        }
        if !section.isProcessList { section = .cpu }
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
