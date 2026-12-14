import AppKit
import Foundation
import ServiceManagement

enum LoginItemStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

protocol LoginItemService: Sendable {
    func currentStatus() -> LoginItemStatus
    func register() throws
    func unregister() async throws
    func openSystemSettings()
}

struct MainAppLoginItemService: LoginItemService {
    static func map(_ status: SMAppService.Status) -> LoginItemStatus {
        switch status {
        case .notRegistered: return .notRegistered
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .notFound
        }
    }

    func currentStatus() -> LoginItemStatus {
        Self.map(SMAppService.mainApp.status)
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() async throws {
        try await SMAppService.mainApp.unregister()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
@Observable
final class LoginItemManager {
    private(set) var enabled = false
    private(set) var needsApproval = false
    private(set) var message: String?
    private(set) var updating = false

    private let service: LoginItemService
    private let bundlePathProvider: () -> String
    private let notificationCenter: NotificationCenter
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?

    init(
        service: LoginItemService = MainAppLoginItemService(),
        bundlePathProvider: @escaping () -> String = { Bundle.main.bundleURL.path },
        notificationCenter: NotificationCenter = .default,
        observeAppActivation: Bool = true
    ) {
        self.service = service
        self.bundlePathProvider = bundlePathProvider
        self.notificationCenter = notificationCenter
        refresh()
        if observeAppActivation {
            activeObserver = notificationCenter.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
    }

    deinit {
        if let activeObserver {
            notificationCenter.removeObserver(activeObserver)
        }
    }

    func refresh() {
        let status = service.currentStatus()
        enabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
        if needsApproval {
            message = "请在「系统设置 → 通用 → 登录项」中允许 MacTask 开机启动。"
        } else if status == .notRegistered || status == .enabled {
            message = nil
        }
    }

    func toggle() async {
        await setEnabled(!enabled)
    }

    func setEnabled(_ value: Bool) async {
        guard !updating else { return }
        if value {
            let bundlePath = bundlePathProvider()
            guard bundlePath.hasPrefix("/Applications/") && bundlePath.hasSuffix(".app") else {
                refresh()
                message = "请先将 MacTask 安装到「应用程序」目录后再开启开机启动。"
                return
            }
        }
        updating = true
        defer { updating = false }
        do {
            if value {
                try service.register()
            } else {
                try await service.unregister()
            }
            refresh()
        } catch {
            refresh()
            message = error.localizedDescription
        }
    }

    func openApprovalSettings() {
        service.openSystemSettings()
    }
}
