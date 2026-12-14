import AppKit
import SwiftUI

enum StatusBarPanelLayout {
    static let gapBelowMenuBar: CGFloat = 6
    static let screenMargin: CGFloat = 8

    static func frame(for size: NSSize, anchor: NSRect, screenFrame: NSRect) -> NSRect {
        let idealX = anchor.midX - size.width / 2
        let minX = screenFrame.minX + screenMargin
        let maxX = max(minX, screenFrame.maxX - size.width - screenMargin)
        let x = min(max(idealX, minX), maxX)

        let idealY = anchor.minY - gapBelowMenuBar - size.height
        let minY = screenFrame.minY + screenMargin
        let maxY = max(minY, screenFrame.maxY - size.height - screenMargin)
        let y = min(max(idealY, minY), maxY)
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

final class MenuPopoverPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        // 使用 popUpMenu 层级并允许加入所有 Space 及全屏辅助空间，确保全屏应用下也能在顶部直接弹出且不切回桌面。
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PanelHostingController<Content: View>: NSHostingController<Content> {
    var onLayoutSizeChange: ((NSSize) -> Void)?
    private var lastReportedSize: NSSize = .zero

    override func viewDidLayout() {
        super.viewDidLayout()
        let fitting = view.fittingSize
        guard fitting.width > 0, fitting.height > 0 else { return }
        if abs(fitting.width - lastReportedSize.width) > 0.5 || abs(fitting.height - lastReportedSize.height) > 0.5
        {
            lastReportedSize = fitting
            onLayoutSizeChange?(fitting)
        }
    }
}

// 原生固定宽度 NSStatusItem + 全屏兼容的按需 NSPanel，避免 SwiftUI MenuBarExtra 渲染开销及 NSPopover 在全屏 Space 下无法显示的问题。
@MainActor
final class StatusBarController: NSObject {
    private let monitor: Monitor
    private let updater: Updater
    private let statusItem: NSStatusItem
    private let panel: MenuPopoverPanel
    private var hostingController: PanelHostingController<MenuPanel>?
    private var activeAnchor: NSRect?
    private var activeScreenFrame: NSRect?
    private var activeAnchorWindow: NSWindow?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var lastDisplayKey: StatusReading.DisplayKey?
    private var lastScale: CGFloat = 0

    var isPanelShown: Bool { panel.isVisible }

    init(monitor: Monitor, updater: Updater) {
        self.monitor = monitor
        self.updater = updater
        self.statusItem = NSStatusBar.system.statusItem(withLength: StatusReading.menuImageSize.width)
        self.panel = MenuPopoverPanel()
        super.init()

        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        monitor.onStatusChange = { [weak self] reading in
            self?.render(reading)
        }
        render(monitor.status)
    }

    func render(_ reading: StatusReading) {
        guard let button = statusItem.button else { return }
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let key = reading.displayKey
        guard key != lastDisplayKey || scale != lastScale else { return }
        lastDisplayKey = key
        lastScale = scale
        button.image = reading.menuImage(scale: scale)
        button.setAccessibilityLabel(reading.accessibilityLabel)
    }

    func closePopover() {
        guard panel.isVisible || hostingController != nil else { return }
        removeDismissMonitors()
        panel.orderOut(nil)
        panel.contentView = nil
        hostingController = nil
        activeAnchor = nil
        activeScreenFrame = nil
        activeAnchorWindow = nil
        statusItem.button?.highlight(false)
        monitor.setVisible(.panel, false)
    }

    func showPopover() {
        guard !panel.isVisible else { return }
        guard let (anchorFrame, screenFrame, anchorWindow) = resolveAnchor() else { return }
        activeAnchor = anchorFrame
        activeScreenFrame = screenFrame
        activeAnchorWindow = anchorWindow

        let root = MenuPanel(
            monitor: monitor,
            updater: updater,
            onOpenMain: { [weak self] in
                self?.closePopover()
                self?.monitor.showMainWindow()
            }
        )
        let hosting = PanelHostingController(rootView: root)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hosting.onLayoutSizeChange = { [weak self] newSize in
            self?.repositionPanel(to: newSize)
        }
        hostingController = hosting

        let container = NSVisualEffectView()
        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.75
        container.effectiveAppearance.performAsCurrentDrawingAppearance {
            container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        }
        container.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        panel.contentView = container

        monitor.setVisible(.panel, true)
        container.layoutSubtreeIfNeeded()
        let initialSize = hosting.view.fittingSize
        let size = NSSize(
            width: max(340, initialSize.width),
            height: max(200, initialSize.height)
        )
        panel.setFrame(
            StatusBarPanelLayout.frame(for: size, anchor: anchorFrame, screenFrame: screenFrame), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.invalidateShadow()
        statusItem.button?.highlight(true)
        installDismissMonitors()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if panel.isVisible {
            closePopover()
            return
        }
        showPopover()
    }

    private func repositionPanel(to size: NSSize) {
        guard panel.isVisible, let anchor = activeAnchor, let screenFrame = activeScreenFrame else { return }
        let frame = StatusBarPanelLayout.frame(for: size, anchor: anchor, screenFrame: screenFrame)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func resolveAnchor() -> (NSRect, NSRect, NSWindow?)? {
        // 多屏及全屏下优先使用触发点击事件的状态栏窗口（含副屏 Replicant），再回退到主状态栏按钮窗口。
        let eventWindow = NSApp.currentEvent?.window
        let buttonWindow = statusItem.button?.window
        let anchorWindow: NSWindow?
        if let eventWindow, eventWindow !== panel, eventWindow !== monitor.mainWindow,
            eventWindow.frame.height <= 64
        {
            anchorWindow = eventWindow
        } else {
            anchorWindow = buttonWindow
        }
        guard let anchorWindow else { return nil }
        let anchorFrame = anchorWindow.frame
        let center = CGPoint(x: anchorFrame.midX, y: anchorFrame.midY)
        let screen =
            NSScreen.screens.first { $0.frame.contains(center) }
            ?? anchorWindow.screen
            ?? NSScreen.main
        guard let screen else { return nil }
        return (anchorFrame, screen.frame, anchorWindow)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                // 副屏 Replicant 按钮点击会触发全局事件，放行给 togglePopover 处理避免“先关后开”。
                if let anchor = self.activeAnchor, anchor.contains(location) { return }
                self.closePopover()
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown])
        {
            [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.closePopover()
                    return nil
                }
                return event
            }
            if event.window === self.panel { return event }
            if event.window === self.statusItem.button?.window || event.window === self.activeAnchorWindow {
                return event
            }
            self.closePopover()
            return event
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
    }
}
