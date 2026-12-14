import AppKit
import SwiftUI

// 原生固定宽度 NSStatusItem + 按需挂载的 NSPopover，避免 SwiftUI MenuBarExtra 每秒重建 AppGraph、主菜单与多屏 KVO 连锁重绘。
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let monitor: Monitor
    private let updater: Updater
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var lastDisplayKey: StatusReading.DisplayKey?
    private var lastScale: CGFloat = 0

    init(monitor: Monitor, updater: Updater) {
        self.monitor = monitor
        self.updater = updater
        self.statusItem = NSStatusBar.system.statusItem(withLength: StatusReading.menuImageSize.width)
        self.popover = NSPopover()
        super.init()

        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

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
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    func showPopover() {
        guard !popover.isShown, let button = statusItem.button else { return }
        let root = MenuPanel(
            monitor: monitor,
            updater: updater,
            onOpenMain: { [weak self] in
                self?.closePopover()
                self?.monitor.showMainWindow()
            }
        )
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        monitor.setVisible(.panel, true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        showPopover()
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.setVisible(.panel, false)
        popover.contentViewController = nil
    }
}
