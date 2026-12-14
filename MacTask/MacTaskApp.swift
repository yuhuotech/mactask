import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var monitor: Monitor?
    var updater: Updater?
    private var statusBar: StatusBarController?

    func attach(monitor: Monitor, updater: Updater) {
        self.monitor = monitor
        self.updater = updater
        monitor.onDockVisibilityChange = { [weak self] showInDock in
            self?.setDockVisible(showInDock)
        }
        if statusBar == nil {
            statusBar = StatusBarController(monitor: monitor, updater: updater)
        }
        updater.startBackgroundChecks()
    }

    private func setDockVisible(_ visible: Bool) {
        if visible {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            return
        }
        // 等主窗口关闭流程在当前 RunLoop 完成后再隐藏 Dock 图标，避免焦点切换闪烁。
        DispatchQueue.main.async { [weak self] in
            guard self?.monitor?.isMainWindowOpen != true else { return }
            if NSApp.activationPolicy() != .accessory {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func showUpdatePanelIfWindowHidden() {
        if monitor?.mainWindow?.isVisible != true {
            statusBar?.showPopover()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let monitor, let updater, statusBar == nil {
            statusBar = StatusBarController(monitor: monitor, updater: updater)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            monitor?.showMainWindow()
        }
        return true
    }
}

@main
struct MacTaskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var monitor = Monitor()
    @State private var updater = Updater()

    var body: some Scene {
        Window("MacTask", id: "main") {
            Dashboard(monitor: monitor, updater: updater)
                .background(WindowObserver(surface: .main, monitor: monitor))
                .onAppear {
                    delegate.attach(monitor: monitor, updater: updater)
                }
        }
        .defaultSize(width: 900, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    delegate.showUpdatePanelIfWindowHidden()
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .disabled(updater.state.isBusy)
            }
        }
    }
}
