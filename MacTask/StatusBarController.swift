import AppKit
import SwiftUI

enum StatusBarPanelLayout {
    static let gapBelowMenuBar: CGFloat = 5
    static let screenMargin: CGFloat = 8
    static let reopenSuppressionInterval: TimeInterval = 0.2

    static func frame(
        for size: NSSize, anchor: NSRect?, screenFrame: NSRect, menuHeight: CGFloat = 24
    ) -> NSRect {
        let width = min(size.width, max(1, screenFrame.width - screenMargin * 2))
        let height = min(size.height, max(1, screenFrame.height - menuHeight - screenMargin * 2))
        let idealX = (anchor?.midX ?? (screenFrame.maxX - width / 2 - 12)) - width / 2
        let minX = screenFrame.minX + screenMargin
        let maxX = max(minX, screenFrame.maxX - width - screenMargin)
        let x = min(max(idealX, minX), maxX)

        let top = min(anchor?.minY ?? (screenFrame.maxY - menuHeight), screenFrame.maxY - menuHeight)
        let minY = screenFrame.minY + screenMargin
        let y = max(minY, top - height - gapBelowMenuBar)
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    static func shouldSuppressReopen(
        closedAt: TimeInterval?, now: TimeInterval, mouseLocation: NSPoint, anchor: NSRect?
    ) -> Bool {
        guard let closedAt, now - closedAt < reopenSuppressionInterval else { return false }
        guard let anchor else { return false }
        return anchor.insetBy(dx: -4, dy: -4).contains(mouseLocation)
    }

    static func shouldDismissOnClick(
        location: NSPoint, panelFrame: NSRect, anchor: NSRect?, isPanelWindow: Bool, isAnchorWindow: Bool
    ) -> Bool {
        if isPanelWindow || isAnchorWindow { return false }
        if panelFrame.contains(location) { return false }
        if let anchor, anchor.contains(location) { return false }
        return true
    }

    static func isSecondaryClick(eventType: NSEvent.EventType?, modifiers: NSEvent.ModifierFlags) -> Bool {
        if eventType == .rightMouseUp { return true }
        return eventType == .leftMouseUp && modifiers.contains(.control)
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
        title = "MacTask 监控面板"
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// 禁用 NSHostingController 默认的自动约束极值计算，避免每次数值刷新触发全树 minSize()/sizeThatFits()。
private final class PanelHostingController<Content: View>: NSHostingController<Content> {
    override init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not implemented")
    }
}

// 原生固定宽度 NSStatusItem + 全屏兼容的按需 NSPanel + 右键快捷菜单。
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private static let panelWidth: CGFloat = 356
    private static let minPanelHeight: CGFloat = 200

    private let monitor: Monitor
    private let updater: Updater
    private let loginItem: LoginItemManager
    private let watchdog: CPUWatchdogController?
    private let statusItem: NSStatusItem
    private let panel: MenuPopoverPanel
    private var panelContainer: NSVisualEffectView?
    private var hostingController: PanelHostingController<MenuPanel>?
    private var lastContentHeight: CGFloat = 0
    private var resizeScheduled = false
    private var activeAnchor: NSRect?
    private var activeScreenFrame: NSRect?
    private var activeAnchorWindow: NSWindow?
    private var previousApplication: NSRunningApplication?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var lastAutoClosedAt: TimeInterval?
    private var lastAutoClosedAnchor: NSRect?
    private var lastDisplayKey: StatusReading.DisplayKey?
    private var lastScale: CGFloat = 0

    var isPanelShown: Bool { panel.isVisible }
    var panelFrame: NSRect { panel.frame }

    init(
        monitor: Monitor,
        updater: Updater,
        loginItem: LoginItemManager,
        watchdog: CPUWatchdogController? = nil
    ) {
        self.monitor = monitor
        self.updater = updater
        self.loginItem = loginItem
        self.watchdog = watchdog
        self.statusItem = NSStatusBar.system.statusItem(withLength: StatusReading.menuImageSize.width)
        self.panel = MenuPopoverPanel()
        super.init()

        statusItem.autosaveName = "MacTaskStatusItem"
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(handleStatusClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "MacTask · 左键展开监控面板，右键打开快捷菜单"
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

    func closePopover(recordAutoDismiss: Bool = false, restoreFocus: Bool = true) {
        guard panel.isVisible else { return }
        if recordAutoDismiss {
            lastAutoClosedAt = ProcessInfo.processInfo.systemUptime
            lastAutoClosedAnchor = activeAnchor
        } else {
            lastAutoClosedAt = nil
            lastAutoClosedAnchor = nil
        }
        removeDismissMonitors()
        panel.orderOut(nil)
        // 复用弹窗宿主视图树避免每次重开全量重建，同时暂停背景模糊与数据订阅保证收起态零开销。
        panelContainer?.state = .inactive
        activeAnchor = nil
        activeScreenFrame = nil
        activeAnchorWindow = nil
        statusItem.button?.highlight(false)
        monitor.setVisible(.panel, false)

        let appToRestore = previousApplication
        previousApplication = nil
        // 收起面板后，如果焦点停在本应用且并非要打开主窗口，则自动归还给先前的活动应用。
        if restoreFocus,
            let appToRestore,
            NSWorkspace.shared.frontmostApplication?.processIdentifier
                == ProcessInfo.processInfo.processIdentifier,
            appToRestore.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            appToRestore.activate()
        }
    }

    private func ensurePopoverContent() -> (NSVisualEffectView, PanelHostingController<MenuPanel>) {
        if let container = panelContainer, let hosting = hostingController {
            return (container, hosting)
        }
        let root = MenuPanel(
            monitor: monitor,
            updater: updater,
            watchdog: watchdog,
            onOpenMain: { [weak self] in
                self?.closePopover(restoreFocus: false)
                self?.monitor.showMainWindow()
            },
            onLayoutNeeded: { [weak self] in
                self?.schedulePanelResize()
            }
        )
        let hosting = PanelHostingController(rootView: root)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hostingController = hosting

        let container = NSVisualEffectView()
        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 15
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.75
        container.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        panel.contentView = container
        panelContainer = container
        return (container, hosting)
    }

    // sizingOptions = [] 禁用了 Auto Layout intrinsicContentSize（fittingSize 恒为 0），
    // 且在 macOS 15 上 @Observable 同步变更不会立即标脏 needsLayout；
    // 先显式标脏并驱动子树布局刷新 SwiftUI 视图树，再按固定宽度通过 sizeThatFits 精确测高。
    private func measurePanelHeight(
        container: NSVisualEffectView,
        hosting: PanelHostingController<MenuPanel>
    ) -> CGFloat {
        container.needsLayout = true
        hosting.view.needsLayout = true
        container.layoutSubtreeIfNeeded()
        let measured = hosting.sizeThatFits(
            in: CGSize(width: Self.panelWidth, height: .greatestFiniteMagnitude)
        ).height
        guard measured.isFinite, measured > 0 else { return Self.minPanelHeight }
        return max(Self.minPanelHeight, ceil(measured))
    }

    func measuredPopoverHeight() -> CGFloat {
        let (container, hosting) = ensurePopoverContent()
        return measurePanelHeight(container: container, hosting: hosting)
    }

    private func schedulePanelResize() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            guard self.panel.isVisible,
                let container = self.panelContainer,
                let hosting = self.hostingController
            else { return }
            let measured = self.measurePanelHeight(container: container, hosting: hosting)
            guard abs(measured - self.lastContentHeight) > 0.5 else { return }
            self.lastContentHeight = measured
            let targetSize = NSSize(width: Self.panelWidth, height: measured)
            self.repositionPanel(to: targetSize)
        }
    }

    func showPopover() {
        guard !panel.isVisible else { return }
        guard let (anchorFrame, screenFrame, anchorWindow) = resolvePlacement() else { return }
        previousApplication = NSWorkspace.shared.frontmostApplication
        activeAnchor = anchorFrame
        activeScreenFrame = screenFrame
        activeAnchorWindow = anchorWindow

        let (container, hosting) = ensurePopoverContent()
        container.state = .active
        container.effectiveAppearance.performAsCurrentDrawingAppearance {
            container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }

        let initialHeight = measurePanelHeight(container: container, hosting: hosting)
        lastContentHeight = initialHeight
        let size = NSSize(width: Self.panelWidth, height: initialHeight)
        let menuHeight = NSStatusBar.system.thickness
        panel.setFrame(
            StatusBarPanelLayout.frame(
                for: size, anchor: anchorFrame, screenFrame: screenFrame, menuHeight: menuHeight),
            display: true
        )
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.invalidateShadow()
        // 在面板布局并显示后再激活采样订阅，避免首次冷建视图树的耗时计入首个采样周期；
        // 若同步后的 panelSnapshot 带有新告警或错误文案，紧接着触发一次合并重测以同步高度。
        monitor.setVisible(.panel, true)
        schedulePanelResize()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
        statusItem.button?.highlight(true)
        installDismissMonitors()
    }

    @objc private func handleStatusClick(_ sender: AnyObject?) {
        let currentEvent = NSApp.currentEvent
        if StatusBarPanelLayout.isSecondaryClick(
            eventType: currentEvent?.type, modifiers: currentEvent?.modifierFlags ?? [])
        {
            closePopover(restoreFocus: false)
            showContextMenu()
            return
        }
        if panel.isVisible {
            closePopover()
            return
        }
        if StatusBarPanelLayout.shouldSuppressReopen(
            closedAt: lastAutoClosedAt, now: ProcessInfo.processInfo.systemUptime,
            mouseLocation: NSEvent.mouseLocation, anchor: lastAutoClosedAnchor)
        {
            lastAutoClosedAt = nil
            lastAutoClosedAnchor = nil
            return
        }
        showPopover()
    }

    func buildContextMenu() -> NSMenu {
        loginItem.refresh()
        let menu = NSMenu()
        menu.addItem(withTitle: "打开主窗口", action: #selector(menuOpenMainWindow), keyEquivalent: "")

        let updateItem: NSMenuItem
        if case .available(let manifest, _) = updater.state {
            updateItem = NSMenuItem(
                title: "更新至 v\(manifest.version) 并重启", action: #selector(menuInstallUpdate), keyEquivalent: "")
        } else {
            updateItem = NSMenuItem(title: "检查更新…", action: #selector(menuCheckUpdates), keyEquivalent: "")
            updateItem.isEnabled = !updater.state.isBusy
        }
        menu.addItem(updateItem)

        menu.addItem(.separator())
        let loginToggle = NSMenuItem(title: "开机自动启动", action: #selector(menuToggleLoginItem), keyEquivalent: "")
        loginToggle.state = loginItem.enabled ? .on : .off
        loginToggle.isEnabled = !loginItem.updating
        menu.addItem(loginToggle)
        if loginItem.needsApproval {
            menu.addItem(withTitle: "打开登录项设置…", action: #selector(menuOpenLoginApproval), keyEquivalent: "")
        }

        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 MacTask", action: #selector(menuQuit), keyEquivalent: "q")

        for item in menu.items where !item.isSeparatorItem {
            item.target = self
        }
        menu.delegate = self
        return menu
    }

    private func showContextMenu() {
        statusItem.menu = buildContextMenu()
        statusItem.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    @objc private func menuOpenMainWindow() {
        monitor.showMainWindow()
    }

    @objc private func menuCheckUpdates() {
        if monitor.mainWindow?.isVisible != true {
            showPopover()
        }
        Task { await updater.checkForUpdates(userInitiated: true) }
    }

    @objc private func menuInstallUpdate() {
        if monitor.mainWindow?.isVisible != true {
            showPopover()
        }
        Task { await updater.installAvailableUpdate() }
    }

    @objc private func menuToggleLoginItem() {
        Task {
            await loginItem.toggle()
            if let message = loginItem.message {
                monitor.notice = message
                if monitor.mainWindow?.isVisible != true {
                    showPopover()
                }
            }
        }
    }

    @objc private func menuOpenLoginApproval() {
        loginItem.openApprovalSettings()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func repositionPanel(to size: NSSize) {
        guard panel.isVisible, let screenFrame = activeScreenFrame else { return }
        let frame = StatusBarPanelLayout.frame(
            for: size, anchor: activeAnchor, screenFrame: screenFrame, menuHeight: NSStatusBar.system.thickness)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func resolvePlacement() -> (NSRect?, NSRect, NSWindow?)? {
        let pointer = NSEvent.mouseLocation
        let activeScreen =
            NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let activeScreen else { return nil }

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

        let rawAnchor: NSRect?
        if let button = statusItem.button, anchorWindow === buttonWindow, let buttonWindow {
            rawAnchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        } else {
            rawAnchor = anchorWindow?.frame
        }

        // 若状态栏按钮位于其他屏幕或桌面，回退为 nil，由 StatusBarPanelLayout 定位在当前活跃屏幕右上角。
        let anchorInActiveScreen: NSRect?
        if let rawAnchor, activeScreen.frame.contains(CGPoint(x: rawAnchor.midX, y: rawAnchor.midY)) {
            anchorInActiveScreen = rawAnchor
        } else {
            anchorInActiveScreen = nil
        }
        return (anchorInActiveScreen, activeScreen.frame, anchorWindow)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                // 副屏 Replicant 按钮或面板内部点击放行，避免“先关后开”或误关。
                guard
                    StatusBarPanelLayout.shouldDismissOnClick(
                        location: location, panelFrame: self.panel.frame, anchor: self.activeAnchor,
                        isPanelWindow: false, isAnchorWindow: false)
                else { return }
                self.closePopover(recordAutoDismiss: true)
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseMask.union(.keyDown)) {
            [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.closePopover()
                    return nil
                }
                return event
            }
            let isPanelWindow = event.window === self.panel
            let isAnchorWindow =
                event.window === self.statusItem.button?.window || event.window === self.activeAnchorWindow
            if StatusBarPanelLayout.shouldDismissOnClick(
                location: NSEvent.mouseLocation, panelFrame: self.panel.frame, anchor: self.activeAnchor,
                isPanelWindow: isPanelWindow, isAnchorWindow: isAnchorWindow)
            {
                self.closePopover(recordAutoDismiss: true)
            }
            return event
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover(recordAutoDismiss: true)
            }
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover(recordAutoDismiss: true)
            }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover(recordAutoDismiss: true, restoreFocus: false)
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
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
    }
}
