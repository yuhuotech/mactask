import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var monitor: Monitor?
    var updater: Updater?
    var loginItem: LoginItemManager?
    var watchdog: CPUWatchdogController?
    private var statusBar: StatusBarController?

    func attach(
        monitor: Monitor,
        updater: Updater,
        loginItem: LoginItemManager,
        watchdog: CPUWatchdogController
    ) {
        self.monitor = monitor
        self.updater = updater
        self.loginItem = loginItem
        self.watchdog = watchdog
        watchdog.onNotice = { [weak monitor] message in
            monitor?.notice = message
        }
        watchdog.attach(to: monitor)
        monitor.onDockVisibilityChange = { [weak self] showInDock in
            self?.setDockVisible(showInDock)
        }
        if statusBar == nil {
            statusBar = StatusBarController(
                monitor: monitor, updater: updater, loginItem: loginItem, watchdog: watchdog)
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
        if let monitor, let updater, let loginItem, statusBar == nil {
            statusBar = StatusBarController(
                monitor: monitor, updater: updater, loginItem: loginItem, watchdog: watchdog)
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
    @State private var loginItem = LoginItemManager()
    @State private var watchdog = CPUWatchdogController()

    var body: some Scene {
        Window("MacTask", id: "main") {
            Dashboard(monitor: monitor, updater: updater, watchdog: watchdog)
                .background(WindowObserver(surface: .main, monitor: monitor))
                .onAppear {
                    delegate.attach(
                        monitor: monitor, updater: updater, loginItem: loginItem, watchdog: watchdog)
                }
        }
        .defaultSize(width: 980, height: 640)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .textEditing) {
                Button("搜索") {
                    monitor.requestSearchFocus()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!monitor.isMainWindowOpen)
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    delegate.showUpdatePanelIfWindowHidden()
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .disabled(updater.state.isBusy)
                Toggle(
                    "开机自动启动",
                    isOn: Binding(
                        get: { loginItem.enabled },
                        set: { enabled in
                            Task {
                                await loginItem.setEnabled(enabled)
                                if let message = loginItem.message {
                                    monitor.notice = message
                                }
                            }
                        }
                    )
                )
                .disabled(loginItem.updating)
            }
        }
    }
}
