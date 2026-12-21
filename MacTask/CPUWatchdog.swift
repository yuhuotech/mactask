import AppKit
import Darwin
import Foundation
import UserNotifications

enum WatchdogTargetKind: String, Codable, CaseIterable, Equatable, Sendable {
    case application
    case executable

    var label: String {
        switch self {
        case .application: "应用程序 (.app)"
        case .executable: "命令行 / 可执行文件"
        }
    }
}

enum WatchdogAggregationMode: String, Codable, CaseIterable, Equatable, Sendable {
    case singleProcess
    case combinedApp

    var label: String {
        switch self {
        case .singleProcess: "单进程超标"
        case .combinedApp: "同应用合计"
        }
    }

    var shortLabel: String {
        switch self {
        case .singleProcess: "单进程"
        case .combinedApp: "应用合计"
        }
    }
}

enum WatchdogAction: String, Codable, CaseIterable, Equatable, Sendable {
    case notifyOnly
    case terminateGracefulThenForce
    case forceKill
    case killAndRestart

    var label: String {
        switch self {
        case .notifyOnly: "仅发送提醒"
        case .terminateGracefulThenForce: "结束（超时强杀）"
        case .forceKill: "直接强制结束"
        case .killAndRestart: "杀掉并重启"
        }
    }

    var shortLabel: String {
        switch self {
        case .notifyOnly: "仅提醒"
        case .terminateGracefulThenForce: "优雅结束"
        case .forceKill: "强制结束"
        case .killAndRestart: "杀掉重启"
        }
    }

    var symbol: String {
        switch self {
        case .notifyOnly: "bell.badge.fill"
        case .terminateGracefulThenForce: "xmark.circle.fill"
        case .forceKill: "bolt.slash.fill"
        case .killAndRestart: "arrow.clockwise.circle.fill"
        }
    }
}

struct CPUWatchdogRule: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var enabled: Bool
    var targetKind: WatchdogTargetKind
    var bundleIdentifier: String?
    var appBundlePath: String?
    var executablePath: String?
    var processNameHint: String
    var cpuThreshold: Double
    var consecutiveChecks: Int
    var checkIntervalSeconds: Int
    var aggregation: WatchdogAggregationMode
    var action: WatchdogAction
    var gracefulTimeoutSeconds: Int
    var cooldownSeconds: Int
    var maxRestartsPerWindow: Int
    var relaunchInBackground: Bool
    var customRestartCommand: String
    var sendSystemNotification: Bool

    init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        targetKind: WatchdogTargetKind = .application,
        bundleIdentifier: String? = nil,
        appBundlePath: String? = nil,
        executablePath: String? = nil,
        processNameHint: String = "",
        cpuThreshold: Double = 100,
        consecutiveChecks: Int = 30,
        checkIntervalSeconds: Int = 60,
        aggregation: WatchdogAggregationMode = .singleProcess,
        action: WatchdogAction = .killAndRestart,
        gracefulTimeoutSeconds: Int = 5,
        cooldownSeconds: Int = 300,
        maxRestartsPerWindow: Int = 3,
        relaunchInBackground: Bool = true,
        customRestartCommand: String = "",
        sendSystemNotification: Bool = true
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.targetKind = targetKind
        self.bundleIdentifier = bundleIdentifier
        self.appBundlePath = appBundlePath
        self.executablePath = executablePath
        self.processNameHint = processNameHint.isEmpty ? name : processNameHint
        self.cpuThreshold = cpuThreshold
        self.consecutiveChecks = consecutiveChecks
        self.checkIntervalSeconds = checkIntervalSeconds
        self.aggregation = aggregation
        self.action = action
        self.gracefulTimeoutSeconds = gracefulTimeoutSeconds
        self.cooldownSeconds = cooldownSeconds
        self.maxRestartsPerWindow = maxRestartsPerWindow
        self.relaunchInBackground = relaunchInBackground
        self.customRestartCommand = customRestartCommand
        self.sendSystemNotification = sendSystemNotification
    }

    var trimmedCustomRestartCommand: String? {
        let trimmed = customRestartCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded =
            trimmed.hasPrefix("~") ? (trimmed as NSString).expandingTildeInPath : trimmed
        let normalized = StorageDeleteGuard.normalize(expanded)
        return normalized.isEmpty ? nil : normalized
    }

    var normalizedAppBundlePath: String? {
        guard let normalized = Self.normalizePath(appBundlePath ?? "") else { return nil }
        return InspectorFormat.revealPath(from: normalized)
    }

    var normalizedExecutablePath: String? {
        Self.normalizePath(executablePath ?? "")
    }

    var canAutoRestart: Bool {
        if trimmedCustomRestartCommand != nil { return true }
        if targetKind == .application, let bundlePath = normalizedAppBundlePath, bundlePath.hasSuffix(".app") {
            return true
        }
        return false
    }

    var targetSummary: String {
        if targetKind == .application, let path = normalizedAppBundlePath {
            return StorageScanEngine.shortDisplayPath(path)
        }
        if let exe = executablePath, !exe.isEmpty {
            return StorageScanEngine.shortDisplayPath(exe)
        }
        return processNameHint
    }

    var intervalDisplayText: String {
        Self.formatInterval(checkIntervalSeconds)
    }

    var triggerDurationSeconds: Int {
        max(1, consecutiveChecks) * max(1, checkIntervalSeconds)
    }

    var triggerDurationText: String {
        Self.formatDuration(triggerDurationSeconds)
    }

    var conditionSummary: String {
        "CPU ≥ \(Int(cpuThreshold.rounded()))% · 每 \(intervalDisplayText) · 连续 \(consecutiveChecks) 次（约 \(triggerDurationText)）· \(aggregation.shortLabel)"
    }

    static func formatInterval(_ seconds: Int) -> String {
        let clamped = max(1, seconds)
        if clamped % 60 == 0 {
            return "\(clamped / 60) 分钟"
        }
        return "\(clamped) 秒"
    }

    static func formatDuration(_ seconds: Int) -> String {
        let total = max(1, seconds)
        if total < 60 { return "\(total) 秒" }
        let minutes = total / 60
        let remSec = total % 60
        if minutes < 60 {
            return remSec == 0 ? "\(minutes) 分钟" : "\(minutes) 分 \(remSec) 秒"
        }
        let hours = minutes / 60
        let remMin = minutes % 60
        return remMin == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remMin) 分钟"
    }

    var restartHint: String {
        if let cmd = trimmedCustomRestartCommand {
            return "使用自定义重启命令：\(cmd)"
        }
        if targetKind == .application, let path = normalizedAppBundlePath, path.hasSuffix(".app") {
            return "结束后自动重新打开 \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        return "非 .app 命令行进程，请填写下方「自定义重启命令」，否则仅结束不重启"
    }

    func sanitized() -> CPUWatchdogRule {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.name.isEmpty {
            copy.name = processNameHint.isEmpty ? "未命名规则" : processNameHint
        }
        let maxCPU = Double(max(4, ProcessInfo.processInfo.activeProcessorCount)) * 100.0
        copy.cpuThreshold = min(max(10, cpuThreshold), max(1600, maxCPU))
        copy.consecutiveChecks = min(max(1, consecutiveChecks), 1_440)
        copy.checkIntervalSeconds = min(max(2, checkIntervalSeconds), 3_600)
        copy.gracefulTimeoutSeconds = min(max(1, gracefulTimeoutSeconds), 60)
        copy.cooldownSeconds = min(max(10, cooldownSeconds), 86_400)
        copy.maxRestartsPerWindow = min(max(1, maxRestartsPerWindow), 20)
        if let bundle = copy.appBundlePath {
            copy.appBundlePath = Self.normalizePath(bundle).map(InspectorFormat.revealPath(from:))
        }
        if let exe = copy.executablePath {
            copy.executablePath = Self.normalizePath(exe)
        }
        if let bid = copy.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) {
            copy.bundleIdentifier = bid.isEmpty ? nil : bid
        }
        return copy
    }

    static func draft(from detail: ProcessDetail) -> CPUWatchdogRule {
        if let appPath = detail.appBundlePath, appPath.hasSuffix(".app") {
            let appName = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            return CPUWatchdogRule(
                name: appName.isEmpty ? detail.name : appName,
                targetKind: .application,
                bundleIdentifier: detail.bundleIdentifier,
                appBundlePath: appPath,
                executablePath: detail.executablePath,
                processNameHint: detail.name,
                cpuThreshold: 120,
                consecutiveChecks: 30,
                checkIntervalSeconds: 60,
                aggregation: .singleProcess,
                action: .killAndRestart
            )
        }
        return CPUWatchdogRule(
            name: detail.name,
            targetKind: .executable,
            bundleIdentifier: detail.bundleIdentifier,
            appBundlePath: nil,
            executablePath: detail.executablePath,
            processNameHint: detail.name,
            cpuThreshold: 100,
            consecutiveChecks: 30,
            checkIntervalSeconds: 60,
            aggregation: .singleProcess,
            action: .terminateGracefulThenForce
        )
    }

    static func draft(fromAppURL url: URL) -> CPUWatchdogRule {
        let bundle = Bundle(url: url)
        let displayName =
            (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return CPUWatchdogRule(
            name: displayName,
            targetKind: .application,
            bundleIdentifier: bundle?.bundleIdentifier,
            appBundlePath: url.path,
            executablePath: bundle?.executablePath,
            processNameHint: displayName,
            cpuThreshold: 120,
            consecutiveChecks: 30,
            checkIntervalSeconds: 60,
            aggregation: .singleProcess,
            action: .killAndRestart
        )
    }
}

struct WatchdogEvent: Identifiable, Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Equatable, Sendable {
        case succeeded
        case notified
        case circuitBroken
        case failed

        var label: String {
            switch self {
            case .succeeded: "已执行"
            case .notified: "已提醒"
            case .circuitBroken: "已熔断"
            case .failed: "执行失败"
            }
        }
    }

    let id: UUID
    let timestamp: Date
    let ruleID: UUID
    let ruleName: String
    let action: WatchdogAction
    let peakCPU: Double
    let affectedPIDs: [Int32]
    let outcome: Outcome
    let detail: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        ruleID: UUID,
        ruleName: String,
        action: WatchdogAction,
        peakCPU: Double,
        affectedPIDs: [Int32],
        outcome: Outcome,
        detail: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.action = action
        self.peakCPU = peakCPU
        self.affectedPIDs = affectedPIDs
        self.outcome = outcome
        self.detail = detail
    }
}

struct WatchdogPersistedState: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var rules: [CPUWatchdogRule]
    var events: [WatchdogEvent]

    static let empty = WatchdogPersistedState(isEnabled: true, rules: [], events: [])
}

struct WatchdogProcessSample: Equatable, Sendable {
    let id: ProcessID
    let name: String
    let cpu: Double?
    let executablePath: String?
    let appBundlePath: String?
    let bundleIdentifier: String?

    init(
        id: ProcessID,
        name: String,
        cpu: Double?,
        executablePath: String?,
        appBundlePath: String? = nil,
        bundleIdentifier: String? = nil
    ) {
        self.id = id
        self.name = name
        self.cpu = cpu
        self.executablePath = executablePath
        if let appBundlePath {
            self.appBundlePath = appBundlePath
        } else if let exe = executablePath {
            let revealed = InspectorFormat.revealPath(from: exe)
            self.appBundlePath = revealed.hasSuffix(".app") ? revealed : nil
        } else {
            self.appBundlePath = nil
        }
        self.bundleIdentifier = bundleIdentifier
    }

    init(row: ProcessRow) {
        self.init(
            id: row.id,
            name: row.name,
            cpu: row.cpu,
            executablePath: row.executablePath
        )
    }
}

struct WatchdogPickerCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let representativeRow: ProcessRow
    let targetPath: String
    let isApplication: Bool
    let processCount: Int
    let peakCPU: Double?

    static func build(
        from rows: [ProcessRow],
        query: String,
        currentPID: Int32 = getpid(),
        isEligible: (Int32) -> Bool = { ProcessTerminator.live.eligibility(pid: $0).allowed }
    ) -> [WatchdogPickerCandidate] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups: [String: [ProcessRow]] = [:]
        var eligibilityCache: [Int32: Bool] = [:]

        for row in rows {
            guard row.id.pid > 1, row.id.pid != currentPID, let exePath = row.executablePath else { continue }
            let allowed: Bool
            if let cached = eligibilityCache[row.id.pid] {
                allowed = cached
            } else {
                allowed = isEligible(row.id.pid)
                eligibilityCache[row.id.pid] = allowed
            }
            guard allowed else { continue }
            let key = InspectorFormat.revealPath(from: exePath)
            groups[key, default: []].append(row)
        }

        var result: [WatchdogPickerCandidate] = []
        result.reserveCapacity(groups.count)
        for (targetPath, members) in groups {
            let isApp = targetPath.hasSuffix(".app")
            // 优先选择主进程（路径不嵌套在 Frameworks/Helpers 中且 PID 最小），确保行代表与图标稳定不跳变。
            let sortedMembers = members.sorted { lhs, rhs in
                let lhsNested = lhs.executablePath?.contains(".app/Contents/Frameworks/") == true
                let rhsNested = rhs.executablePath?.contains(".app/Contents/Frameworks/") == true
                if lhsNested != rhsNested { return !lhsNested }
                return lhs.id.pid < rhs.id.pid
            }
            guard let rep = sortedMembers.first else { continue }
            let displayName: String
            if isApp {
                let appStem = URL(fileURLWithPath: targetPath).deletingPathExtension().lastPathComponent
                displayName = appStem.isEmpty ? rep.name : appStem
            } else {
                displayName = rep.name
            }

            if !term.isEmpty {
                let matched =
                    displayName.localizedCaseInsensitiveContains(term)
                    || targetPath.localizedCaseInsensitiveContains(term)
                    || members.contains {
                        $0.name.localizedCaseInsensitiveContains(term) || String($0.id.pid).contains(term)
                    }
                guard matched else { continue }
            }

            let peakCPU = members.compactMap(\.cpu).max()
            result.append(
                WatchdogPickerCandidate(
                    id: targetPath,
                    displayName: displayName,
                    representativeRow: rep,
                    targetPath: targetPath,
                    isApplication: isApp,
                    processCount: members.count,
                    peakCPU: peakCPU
                )
            )
        }

        // 严格按名称字符序稳定排序（忽略大小写、数字自然序），保证 CPU 数值刷新时列表顺序纹丝不动。
        return result.sorted { lhs, rhs in
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }
}

struct WatchdogRuleRuntime: Equatable, Sendable {
    var consecutiveHits: Int = 0
    var lastEvaluatedAt: Date?
    var cooldownUntil: Date?
    var restartTimestamps: [Date] = []
    var circuitBroken: Bool = false
    var lastObservedCPU: Double?
    var matchedProcessCount: Int = 0
    var lastMatchedPIDs: [Int32] = []
}

struct WatchdogTrigger: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case execute
        case tripCircuitBreaker(recentRestarts: Int)
    }

    let rule: CPUWatchdogRule
    let measuredCPU: Double
    let targets: [WatchdogProcessSample]
    let kind: Kind
}

struct CPUWatchdogEngine: Sendable {
    static let restartWindowSeconds: TimeInterval = 600
    static let intervalJitterTolerance: TimeInterval = 0.25

    private let currentPID: Int32
    private(set) var states: [UUID: WatchdogRuleRuntime] = [:]

    init(currentPID: Int32 = getpid()) {
        self.currentPID = currentPID
    }

    func runtime(for ruleID: UUID) -> WatchdogRuleRuntime {
        states[ruleID] ?? WatchdogRuleRuntime()
    }

    private struct CompiledRuleMatcher {
        let targetKind: WatchdogTargetKind
        let appBundlePath: String?
        let bundleIdentifier: String?
        let executablePath: String?
        let processNameHint: String

        init(rule: CPUWatchdogRule) {
            self.targetKind = rule.targetKind
            self.appBundlePath = rule.normalizedAppBundlePath
            let bid = rule.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.bundleIdentifier = (bid?.isEmpty == false) ? bid : nil
            self.executablePath = rule.normalizedExecutablePath
            self.processNameHint = rule.processNameHint
        }

        func matches(sample: WatchdogProcessSample, currentPID: Int32) -> Bool {
            guard sample.id.pid > 1, sample.id.pid != currentPID else { return false }
            switch targetKind {
            case .application:
                if let ruleApp = appBundlePath, let sampleApp = sample.appBundlePath,
                    StorageDeleteGuard.normalize(sampleApp) == ruleApp
                {
                    return true
                }
                if let ruleBid = bundleIdentifier,
                    let sampleBid = sample.bundleIdentifier, sampleBid == ruleBid
                {
                    return true
                }
                if let ruleExe = executablePath,
                    let sampleExe = sample.executablePath,
                    StorageDeleteGuard.normalize(sampleExe) == ruleExe
                {
                    return true
                }
                return false
            case .executable:
                if let ruleExe = executablePath,
                    let sampleExe = sample.executablePath
                {
                    return StorageDeleteGuard.normalize(sampleExe) == ruleExe
                }
                return !processNameHint.isEmpty && sample.name == processNameHint
            }
        }
    }

    func matches(rule: CPUWatchdogRule, sample: WatchdogProcessSample) -> Bool {
        CompiledRuleMatcher(rule: rule).matches(sample: sample, currentPID: currentPID)
    }

    mutating func evaluate(
        rules: [CPUWatchdogRule],
        samples: [WatchdogProcessSample],
        now: Date,
        inFlightRuleIDs: Set<UUID> = []
    ) -> [WatchdogTrigger] {
        let activeIDs = Set(rules.map(\.id))
        states = states.filter { activeIDs.contains($0.key) }

        var triggers: [WatchdogTrigger] = []
        for rule in rules {
            var state = states[rule.id] ?? WatchdogRuleRuntime()
            state.restartTimestamps.removeAll { ts in
                let age = now.timeIntervalSince(ts)
                return age > Self.restartWindowSeconds || age < 0
            }
            if let cooldownUntil = state.cooldownUntil,
                cooldownUntil.timeIntervalSince(now) > Double(rule.cooldownSeconds)
            {
                // 系统时钟回拨导致冷却截止时间异常靠后时自动解除，避免规则长期失效。
                state.cooldownUntil = nil
            }

            let matcher = CompiledRuleMatcher(rule: rule)
            let matched = samples.filter { matcher.matches(sample: $0, currentPID: currentPID) }
            state.matchedProcessCount = matched.count
            state.lastMatchedPIDs = matched.map(\.id.pid)

            guard rule.enabled else {
                state.consecutiveHits = 0
                state.lastObservedCPU = Self.measuredCPU(for: rule.aggregation, matched: matched)
                states[rule.id] = state
                continue
            }

            if state.circuitBroken || inFlightRuleIDs.contains(rule.id) {
                state.consecutiveHits = 0
                state.lastObservedCPU = Self.measuredCPU(for: rule.aggregation, matched: matched)
                states[rule.id] = state
                continue
            }

            // 遵守每条规则的检测间隔，防止高频快照提前累计次数；遇到时钟回拨则重置节拍基线而非冻结评估。
            if let lastEval = state.lastEvaluatedAt {
                let elapsed = now.timeIntervalSince(lastEval)
                if elapsed < 0 {
                    state.lastEvaluatedAt = nil
                    state.consecutiveHits = 0
                } else if elapsed < Double(rule.checkIntervalSeconds) - Self.intervalJitterTolerance {
                    state.lastObservedCPU = Self.measuredCPU(for: rule.aggregation, matched: matched)
                    states[rule.id] = state
                    continue
                }
            }

            guard !matched.isEmpty else {
                state.consecutiveHits = 0
                state.lastObservedCPU = nil
                state.lastEvaluatedAt = nil
                states[rule.id] = state
                continue
            }

            guard let measured = Self.measuredCPU(for: rule.aggregation, matched: matched) else {
                // 首帧热身阶段尚无 CPU 读数，跳过本次且不消耗 lastEvaluatedAt。
                states[rule.id] = state
                continue
            }
            state.lastEvaluatedAt = now
            state.lastObservedCPU = measured

            if let cooldownUntil = state.cooldownUntil, now < cooldownUntil {
                state.consecutiveHits = 0
                states[rule.id] = state
                continue
            }

            if measured >= rule.cpuThreshold {
                state.consecutiveHits += 1
            } else {
                state.consecutiveHits = 0
            }

            if state.consecutiveHits >= rule.consecutiveChecks {
                state.consecutiveHits = 0
                state.cooldownUntil = now.addingTimeInterval(Double(rule.cooldownSeconds))
                let targets = Self.selectTargets(for: rule, matched: matched)
                if rule.action == .killAndRestart,
                    state.restartTimestamps.count >= rule.maxRestartsPerWindow
                {
                    state.circuitBroken = true
                    triggers.append(
                        WatchdogTrigger(
                            rule: rule,
                            measuredCPU: measured,
                            targets: targets,
                            kind: .tripCircuitBreaker(recentRestarts: state.restartTimestamps.count)
                        )
                    )
                } else {
                    if rule.action == .killAndRestart {
                        state.restartTimestamps.append(now)
                    }
                    triggers.append(
                        WatchdogTrigger(
                            rule: rule,
                            measuredCPU: measured,
                            targets: targets,
                            kind: .execute
                        )
                    )
                }
            }

            states[rule.id] = state
        }
        return triggers
    }

    mutating func resetCircuitBreaker(ruleID: UUID) {
        guard var state = states[ruleID] else { return }
        state.circuitBroken = false
        state.consecutiveHits = 0
        state.cooldownUntil = nil
        state.restartTimestamps.removeAll()
        states[ruleID] = state
    }

    mutating func resetConsecutiveHits() {
        for key in states.keys {
            states[key]?.consecutiveHits = 0
            states[key]?.lastEvaluatedAt = nil
        }
    }

    private static func measuredCPU(for mode: WatchdogAggregationMode, matched: [WatchdogProcessSample]) -> Double?
    {
        let values = matched.compactMap(\.cpu)
        guard !values.isEmpty else { return nil }
        switch mode {
        case .singleProcess:
            return values.max()
        case .combinedApp:
            return values.reduce(0, +)
        }
    }

    private static func selectTargets(for rule: CPUWatchdogRule, matched: [WatchdogProcessSample])
        -> [WatchdogProcessSample]
    {
        // 若动作是重启整个 .app，需要统一结束该 .app 下的主进程与所有 Helper 子进程后再重启。
        if rule.action == .killAndRestart && rule.targetKind == .application {
            return matched.sorted { ($0.cpu ?? -1) > ($1.cpu ?? -1) }
        }
        switch rule.aggregation {
        case .combinedApp:
            return matched.sorted { ($0.cpu ?? -1) > ($1.cpu ?? -1) }
        case .singleProcess:
            let over = matched.filter { ($0.cpu ?? -1) >= rule.cpuThreshold }
                .sorted { ($0.cpu ?? -1) > ($1.cpu ?? -1) }
            if !over.isEmpty { return over }
            return matched.max(by: { ($0.cpu ?? -1) < ($1.cpu ?? -1) }).map { [$0] } ?? []
        }
    }
}

enum NotificationPermissionStatus: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unavailableInUnbundledRun

    var label: String {
        switch self {
        case .notDetermined: "通知未授权"
        case .authorized: "系统通知已开启"
        case .denied: "系统通知被拒"
        case .unavailableInUnbundledRun: "仅打包 .app 可用通知"
        }
    }
}

protocol WatchdogNotificationDelivering: Sendable {
    func permissionStatus() async -> NotificationPermissionStatus
    func requestAuthorization() async -> NotificationPermissionStatus
    func post(title: String, body: String, identifier: String) async -> Bool
    @MainActor func openSystemSettings()
}

private final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable
{
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}

final class MacOSNotificationService: WatchdogNotificationDelivering, @unchecked Sendable {
    private let delegate = ForegroundNotificationDelegate()
    private let isBundledAppProvider: @Sendable () -> Bool

    init(
        isBundledAppProvider: @escaping @Sendable () -> Bool = {
            Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        }
    ) {
        self.isBundledAppProvider = isBundledAppProvider
    }

    private func centerIfAvailable() -> UNUserNotificationCenter? {
        guard isBundledAppProvider() else { return nil }
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = delegate
        }
        return center
    }

    static func mapStatus(_ status: UNAuthorizationStatus) -> NotificationPermissionStatus {
        switch status {
        case .authorized, .provisional:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    func permissionStatus() async -> NotificationPermissionStatus {
        guard let center = centerIfAvailable() else { return .unavailableInUnbundledRun }
        let settings = await center.notificationSettings()
        return Self.mapStatus(settings.authorizationStatus)
    }

    func requestAuthorization() async -> NotificationPermissionStatus {
        guard let center = centerIfAvailable() else { return .unavailableInUnbundledRun }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await permissionStatus()
    }

    func post(title: String, body: String, identifier: String) async -> Bool {
        guard let center = centerIfAvailable() else { return false }
        var status = await permissionStatus()
        if status == .notDetermined {
            status = await requestAuthorization()
        }
        guard status == .authorized else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    @MainActor
    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct WatchdogActionExecutor: Sendable {
    typealias TerminateFn =
        @MainActor @Sendable (ProcessTerminationTarget, ProcessTerminationMode)
        -> ProcessTerminationResult
    typealias IsAliveFn = @Sendable (Int32, Int64?) -> Bool
    typealias SleepFn = @Sendable (Duration) async -> Void
    typealias LaunchAppFn = @MainActor @Sendable (URL, Bool) async throws -> Void
    typealias RunCommandFn = @Sendable (String) async throws -> Void
    typealias FileExistsFn = @Sendable (String) -> Bool

    private let terminateProcess: TerminateFn
    private let isProcessAlive: IsAliveFn
    private let sleep: SleepFn
    private let launchApp: LaunchAppFn
    private let runCommand: RunCommandFn
    private let fileExists: FileExistsFn

    init(
        terminateProcess: @escaping TerminateFn = { target, mode in
            ProcessTerminator.live.terminate(target, mode: mode)
        },
        isProcessAlive: @escaping IsAliveFn = { pid, start in
            ProcessTerminator.live.isAlive(pid: pid, expectedStartMicros: start)
        },
        sleep: @escaping SleepFn = { duration in
            try? await Task.sleep(for: duration)
        },
        launchApp: @escaping LaunchAppFn = { url, inBackground in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = !inBackground
            config.createsNewApplicationInstance = false
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        },
        runCommand: @escaping RunCommandFn = WatchdogActionExecutor.runDetachedShellCommand(_:),
        fileExists: @escaping FileExistsFn = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.terminateProcess = terminateProcess
        self.isProcessAlive = isProcessAlive
        self.sleep = sleep
        self.launchApp = launchApp
        self.runCommand = runCommand
        self.fileExists = fileExists
    }

    static let live = WatchdogActionExecutor()

    func execute(_ trigger: WatchdogTrigger, now: Date = Date()) async -> WatchdogEvent {
        let rule = trigger.rule
        let pids = trigger.targets.map(\.id.pid)
        let cpuText = percent(trigger.measuredCPU)

        if case .tripCircuitBreaker(let recentRestarts) = trigger.kind {
            return WatchdogEvent(
                timestamp: now,
                ruleID: rule.id,
                ruleName: rule.name,
                action: rule.action,
                peakCPU: trigger.measuredCPU,
                affectedPIDs: pids,
                outcome: .circuitBroken,
                detail: "10 分钟内已连续重启 \(recentRestarts) 次（当前 \(cpuText)），已自动熔断暂停重启，请人工排查"
            )
        }

        if rule.action == .notifyOnly {
            return WatchdogEvent(
                timestamp: now,
                ruleID: rule.id,
                ruleName: rule.name,
                action: rule.action,
                peakCPU: trigger.measuredCPU,
                affectedPIDs: pids,
                outcome: .notified,
                detail: "连续 \(rule.consecutiveChecks) 次超过阈值（当前 \(cpuText)），已发送提醒"
            )
        }

        let killResult = await terminateTargets(
            trigger.targets,
            forceDirectly: rule.action == .forceKill,
            gracefulTimeoutSeconds: rule.gracefulTimeoutSeconds
        )
        guard killResult.success else {
            return WatchdogEvent(
                timestamp: now,
                ruleID: rule.id,
                ruleName: rule.name,
                action: rule.action,
                peakCPU: trigger.measuredCPU,
                affectedPIDs: pids,
                outcome: .failed,
                detail: killResult.summary
            )
        }

        guard rule.action == .killAndRestart else {
            return WatchdogEvent(
                timestamp: now,
                ruleID: rule.id,
                ruleName: rule.name,
                action: rule.action,
                peakCPU: trigger.measuredCPU,
                affectedPIDs: pids,
                outcome: .succeeded,
                detail: "CPU 达 \(cpuText)，\(killResult.summary)"
            )
        }

        // 优先使用用户配置的自定义重启命令，其次对 .app 包走 NSWorkspace 拉起。
        if let command = rule.trimmedCustomRestartCommand {
            do {
                try await runCommand(command)
                return WatchdogEvent(
                    timestamp: now,
                    ruleID: rule.id,
                    ruleName: rule.name,
                    action: rule.action,
                    peakCPU: trigger.measuredCPU,
                    affectedPIDs: pids,
                    outcome: .succeeded,
                    detail: "CPU 达 \(cpuText)，已结束进程并执行自定义重启命令"
                )
            } catch {
                return WatchdogEvent(
                    timestamp: now,
                    ruleID: rule.id,
                    ruleName: rule.name,
                    action: rule.action,
                    peakCPU: trigger.measuredCPU,
                    affectedPIDs: pids,
                    outcome: .failed,
                    detail: "已结束进程，但自定义重启命令执行失败：\(error.localizedDescription)"
                )
            }
        }

        if let appPath = rule.normalizedAppBundlePath, appPath.hasSuffix(".app") {
            guard fileExists(appPath) else {
                return WatchdogEvent(
                    timestamp: now,
                    ruleID: rule.id,
                    ruleName: rule.name,
                    action: rule.action,
                    peakCPU: trigger.measuredCPU,
                    affectedPIDs: pids,
                    outcome: .failed,
                    detail: "已结束进程，但未找到应用包 \(appPath)"
                )
            }
            do {
                try await launchApp(URL(fileURLWithPath: appPath), rule.relaunchInBackground)
                return WatchdogEvent(
                    timestamp: now,
                    ruleID: rule.id,
                    ruleName: rule.name,
                    action: rule.action,
                    peakCPU: trigger.measuredCPU,
                    affectedPIDs: pids,
                    outcome: .succeeded,
                    detail: "CPU 达 \(cpuText)，已结束并重新启动 \(URL(fileURLWithPath: appPath).lastPathComponent)"
                )
            } catch {
                return WatchdogEvent(
                    timestamp: now,
                    ruleID: rule.id,
                    ruleName: rule.name,
                    action: rule.action,
                    peakCPU: trigger.measuredCPU,
                    affectedPIDs: pids,
                    outcome: .failed,
                    detail: "已结束进程，但重启应用失败：\(error.localizedDescription)"
                )
            }
        }

        return WatchdogEvent(
            timestamp: now,
            ruleID: rule.id,
            ruleName: rule.name,
            action: rule.action,
            peakCPU: trigger.measuredCPU,
            affectedPIDs: pids,
            outcome: .failed,
            detail: "已结束进程，但该目标非 .app 且未配置自定义重启命令，无法自动重启"
        )
    }

    private func terminateTargets(
        _ targets: [WatchdogProcessSample],
        forceDirectly: Bool,
        gracefulTimeoutSeconds: Int
    ) async -> (success: Bool, summary: String) {
        guard !targets.isEmpty else {
            return (false, "未找到可操作的目标进程")
        }

        let initialMode: ProcessTerminationMode = forceDirectly ? .force : .graceful
        var sentCount = 0
        var alreadyExitedCount = 0
        var deniedCount = 0
        var lastFailure: String?
        var tracked: [WatchdogProcessSample] = []

        for sample in targets {
            let target = ProcessTerminationTarget(
                pid: sample.id.pid, name: sample.name, expectedStartMicros: sample.id.start)
            let result = await terminateProcess(target, initialMode)
            switch result {
            case .signalSent:
                sentCount += 1
                tracked.append(sample)
            case .alreadyExited:
                alreadyExitedCount += 1
            case .permissionDenied:
                deniedCount += 1
            case .protectedProcess(let reason):
                lastFailure = reason
            case .failed(let reason):
                lastFailure = reason
            }
        }

        guard sentCount > 0 || alreadyExitedCount > 0 else {
            if deniedCount > 0 {
                return (false, "权限不足，无法结束目标进程（\(deniedCount) 个）")
            }
            return (false, lastFailure ?? "结束目标进程失败")
        }

        if !forceDirectly && !tracked.isEmpty {
            let pollSteps = max(1, gracefulTimeoutSeconds * 5)
            for _ in 0..<pollSteps {
                tracked.removeAll { !isProcessAlive($0.id.pid, $0.id.start) }
                if tracked.isEmpty { break }
                await sleep(.milliseconds(200))
            }
            if !tracked.isEmpty {
                for sample in tracked {
                    let target = ProcessTerminationTarget(
                        pid: sample.id.pid, name: sample.name, expectedStartMicros: sample.id.start)
                    _ = await terminateProcess(target, .force)
                }
                for _ in 0..<5 {
                    tracked.removeAll { !isProcessAlive($0.id.pid, $0.id.start) }
                    if tracked.isEmpty { break }
                    await sleep(.milliseconds(200))
                }
            }
        } else if !tracked.isEmpty {
            for _ in 0..<5 {
                tracked.removeAll { !isProcessAlive($0.id.pid, $0.id.start) }
                if tracked.isEmpty { break }
                await sleep(.milliseconds(150))
            }
        }

        if !tracked.isEmpty {
            return (false, "仍有 \(tracked.count) 个进程未在超时内退出")
        }
        let total = sentCount + alreadyExitedCount
        return (true, forceDirectly ? "已强制结束 \(total) 个进程" : "已安全结束 \(total) 个进程")
    }

    static func runDetachedShellCommand(_ command: String) async throws {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            // 短暂观察是否立即因语法/路径错误非零退出，常驻命令则直接放行后台运行。
            try await Task.sleep(for: .milliseconds(150))
            if !process.isRunning && process.terminationStatus != 0 {
                throw NSError(
                    domain: "MacTaskWatchdog",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: "命令异常退出（状态码 \(process.terminationStatus)）"]
                )
            }
        }.value
    }
}

actor WatchdogBackgroundSampler {
    private var previousTime: UInt64?
    private var previousCPU: [ProcessID: UInt64] = [:]
    private var metaCache: [ProcessID: (comm: String, full: String, path: String?)] = [:]

    func sample(reset: Bool) -> [WatchdogProcessSample] {
        if reset {
            previousTime = nil
            previousCPU.removeAll(keepingCapacity: true)
            metaCache.removeAll(keepingCapacity: true)
        }
        guard let list = try? DarwinSysctl.readProcessList() else { return [] }

        let nowTicks = mach_absolute_time()
        let elapsed = previousTime.map { nowTicks - $0 } ?? 0
        var nextCPU = [ProcessID: UInt64](minimumCapacity: list.count)
        var nextMeta = [ProcessID: (comm: String, full: String, path: String?)](minimumCapacity: list.count)
        var nameBuf = [CChar](repeating: 0, count: 256)
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var results: [WatchdogProcessSample] = []
        results.reserveCapacity(list.count)

        let euid = geteuid()
        for entry in list {
            var proc = entry.kp_proc
            guard proc.p_stat != SZOMB, SystemSampler.canQueryProcessRusage(entry: entry, effectiveUID: euid)
            else { continue }
            let pid = proc.p_pid
            let start = proc.p_un.__p_starttime
            let id = ProcessID(pid: pid, start: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
            var info = rusage_info_v0()
            let rStatus = withUnsafeMutableBytes(of: &info) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            }
            guard rStatus == 0, info.ri_proc_exit_abstime == 0 else { continue }
            let total = info.ri_user_time &+ info.ri_system_time
            nextCPU[id] = total
            let cpu = ProcessRow.percent(current: total, previous: previousCPU[id], elapsed: elapsed)

            let comm = withUnsafeBytes(of: &proc.p_comm) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            let fullName: String
            let exePath: String?
            if let cached = metaCache[id], cached.comm == comm {
                fullName = cached.full
                exePath = cached.path
            } else {
                let nLen = proc_name(pid, &nameBuf, 256)
                fullName =
                    nLen > 0
                    ? String(decoding: nameBuf.prefix(Int(nLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    : comm
                let pLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
                exePath =
                    pLen > 0
                    ? String(decoding: pathBuf.prefix(Int(pLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    : nil
            }
            nextMeta[id] = (comm, fullName, exePath)
            results.append(WatchdogProcessSample(id: id, name: fullName, cpu: cpu, executablePath: exePath))
        }

        previousCPU = nextCPU
        metaCache = nextMeta
        previousTime = nowTicks
        return results
    }
}

enum WatchdogStore {
    static let defaultURL: URL = {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support")
        return base.appendingPathComponent("MacTask", isDirectory: true)
            .appendingPathComponent("cpu-watchdog.json")
    }()

    static func load(from url: URL) -> WatchdogPersistedState {
        guard let data = try? Data(contentsOf: url) else { return .empty }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(WatchdogPersistedState.self, from: data)) ?? .empty
    }

    static func save(_ state: WatchdogPersistedState, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor
@Observable
final class CPUWatchdogController {
    private static let maxStoredEvents = 60

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            persist()
            syncBackgroundPolling()
        }
    }
    private(set) var rules: [CPUWatchdogRule]
    private(set) var events: [WatchdogEvent]
    private(set) var runtimeByRule: [UUID: WatchdogRuleRuntime] = [:]
    private(set) var notificationPermission: NotificationPermissionStatus = .notDetermined
    private(set) var isBackgroundPolling = false
    private(set) var lastBannerMessage: String?

    var onNotice: ((String) -> Void)?

    private let storageURL: URL
    private let executor: WatchdogActionExecutor
    private let notifier: any WatchdogNotificationDelivering
    private let backgroundSampler: WatchdogBackgroundSampler
    private var engine: CPUWatchdogEngine
    private var monitorPollingActive = false
    private var sleeping = false
    private var backgroundGeneration: UInt64 = 0
    @ObservationIgnored nonisolated(unsafe) private var backgroundTask: Task<Void, Never>?
    private var inFlightRules: Set<UUID> = []

    deinit {
        backgroundTask?.cancel()
    }

    var enabledRuleCount: Int {
        rules.filter(\.enabled).count
    }

    var isActivelyMonitoring: Bool {
        isEnabled && enabledRuleCount > 0 && !sleeping
    }

    var latestEvent: WatchdogEvent? {
        events.first
    }

    init(
        storageURL: URL = WatchdogStore.defaultURL,
        executor: WatchdogActionExecutor = .live,
        notifier: any WatchdogNotificationDelivering = MacOSNotificationService(),
        currentPID: Int32 = getpid()
    ) {
        self.storageURL = storageURL
        self.executor = executor
        self.notifier = notifier
        self.backgroundSampler = WatchdogBackgroundSampler()
        self.engine = CPUWatchdogEngine(currentPID: currentPID)

        let loaded = WatchdogStore.load(from: storageURL)
        self.isEnabled = loaded.isEnabled
        self.rules = loaded.rules.map { $0.sanitized() }
        self.events = Array(loaded.events.prefix(Self.maxStoredEvents))
    }

    func attach(to monitor: Monitor) {
        monitorPollingActive = monitor.isPollingActive
        sleeping = monitor.isSleeping
        monitor.onSnapshotUpdate = { [weak self] snapshot in
            self?.ingest(snapshot: snapshot)
        }
        monitor.onPollingStateChange = { [weak self] active in
            self?.setMonitorPollingActive(active)
        }
        monitor.onSleepStateChange = { [weak self] isSleeping in
            self?.setSleeping(isSleeping)
        }
        Task { await refreshNotificationStatus() }
        syncBackgroundPolling()
    }

    func refreshNotificationStatus() async {
        notificationPermission = await notifier.permissionStatus()
    }

    func requestNotificationPermission() async {
        notificationPermission = await notifier.requestAuthorization()
    }

    func openNotificationSettings() {
        notifier.openSystemSettings()
    }

    func sendTestNotification() async {
        let sent = await notifier.post(
            title: "MacTask CPU 守护测试",
            body: "系统通知工作正常，规则触发时将通过此通道提醒。",
            identifier: "mactask-watchdog-test-\(UUID().uuidString)"
        )
        await refreshNotificationStatus()
        let message = sent ? "已发送测试通知" : "系统通知未开启，请先授权通知权限"
        lastBannerMessage = message
        onNotice?(message)
    }

    func addOrUpdateRule(_ rule: CPUWatchdogRule) {
        let clean = rule.sanitized()
        if let index = rules.firstIndex(where: { $0.id == clean.id }) {
            rules[index] = clean
        } else {
            rules.insert(clean, at: 0)
        }
        persist()
        syncBackgroundPolling()
    }

    func deleteRule(id: UUID) {
        rules.removeAll { $0.id == id }
        runtimeByRule.removeValue(forKey: id)
        persist()
        syncBackgroundPolling()
    }

    func toggleRule(id: UUID, enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].enabled = enabled
        if enabled {
            engine.resetCircuitBreaker(ruleID: id)
            runtimeByRule[id] = engine.runtime(for: id)
        }
        persist()
        syncBackgroundPolling()
    }

    func resetCircuitBreaker(id: UUID) {
        engine.resetCircuitBreaker(ruleID: id)
        runtimeByRule[id] = engine.runtime(for: id)
        lastBannerMessage = "已重置熔断状态，恢复自动监控"
    }

    func clearEvents() {
        events.removeAll()
        lastBannerMessage = nil
        persist()
    }

    func hasRuleMatching(process: ProcessRow) -> Bool {
        let sample = WatchdogProcessSample(row: process)
        return rules.contains { $0.enabled && engine.matches(rule: $0, sample: sample) }
    }

    func setMonitorPollingActive(_ active: Bool) {
        guard monitorPollingActive != active else { return }
        monitorPollingActive = active
        syncBackgroundPolling()
    }

    func setSleeping(_ isSleeping: Bool) {
        guard sleeping != isSleeping else { return }
        sleeping = isSleeping
        engine.resetConsecutiveHits()
        syncRuntimeSnapshot()
        syncBackgroundPolling()
    }

    func ingest(snapshot: Snapshot) {
        guard snapshot.processError == nil, let timestamp = snapshot.timestamp else { return }
        guard isEnabled, !sleeping, !rules.isEmpty else {
            syncRuntimeSnapshot()
            return
        }
        let samples = snapshot.rows.map(WatchdogProcessSample.init(row:))
        evaluateSamples(samples, now: timestamp)
    }

    func evaluateSamples(_ samples: [WatchdogProcessSample], now: Date = Date()) {
        guard isEnabled, !sleeping, !rules.isEmpty else {
            syncRuntimeSnapshot()
            return
        }
        let triggers = engine.evaluate(
            rules: rules, samples: samples, now: now, inFlightRuleIDs: inFlightRules)
        syncRuntimeSnapshot()
        for trigger in triggers {
            dispatchTrigger(trigger, now: now)
        }
    }

    private func dispatchTrigger(_ trigger: WatchdogTrigger, now: Date) {
        guard !inFlightRules.contains(trigger.rule.id) else { return }
        inFlightRules.insert(trigger.rule.id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlightRules.remove(trigger.rule.id) }
            let event = await self.executor.execute(trigger, now: now)
            self.recordEvent(event, notify: trigger.rule.sendSystemNotification)
        }
    }

    private func recordEvent(_ event: WatchdogEvent, notify: Bool) {
        events.insert(event, at: 0)
        if events.count > Self.maxStoredEvents {
            events.removeLast(events.count - Self.maxStoredEvents)
        }
        let banner = "CPU 守护 · \(event.ruleName)：\(event.detail)"
        lastBannerMessage = banner
        onNotice?(banner)
        persist()

        if notify {
            let title: String
            switch event.outcome {
            case .circuitBroken:
                title = "CPU 守护已熔断：\(event.ruleName)"
            case .failed:
                title = "CPU 守护执行失败：\(event.ruleName)"
            case .notified:
                title = "CPU 持续超标提醒：\(event.ruleName)"
            case .succeeded:
                title = "CPU 守护已处理：\(event.ruleName)"
            }
            Task { [notifier] in
                _ = await notifier.post(
                    title: title,
                    body: event.detail,
                    identifier: "mactask-watchdog-\(event.id.uuidString)"
                )
            }
        }
    }

    private func syncRuntimeSnapshot() {
        var next: [UUID: WatchdogRuleRuntime] = [:]
        next.reserveCapacity(rules.count)
        for rule in rules {
            next[rule.id] = engine.runtime(for: rule.id)
        }
        runtimeByRule = next
    }

    private func syncBackgroundPolling() {
        // UI 可见时直接复用 Monitor 的进程采样，不重复扫描；仅当 UI 关闭且有启用规则时开启轻量后台巡检。
        let shouldRunBackground = isActivelyMonitoring && !monitorPollingActive
        guard shouldRunBackground else {
            backgroundGeneration &+= 1
            backgroundTask?.cancel()
            backgroundTask = nil
            isBackgroundPolling = false
            return
        }
        guard backgroundTask == nil else { return }
        backgroundGeneration &+= 1
        let generation = backgroundGeneration
        isBackgroundPolling = true
        backgroundTask = Task.detached(priority: .utility) { [weak self, backgroundSampler] in
            var first = true
            while !Task.isCancelled {
                let shouldContinue = await MainActor.run { [weak self] () -> (active: Bool, minInterval: Int) in
                    guard let self, self.backgroundGeneration == generation,
                        self.isActivelyMonitoring, !self.monitorPollingActive
                    else {
                        return (false, 60)
                    }
                    let minInterval = self.rules.filter(\.enabled).map(\.checkIntervalSeconds).min() ?? 60
                    return (true, minInterval)
                }
                guard shouldContinue.active else { break }

                let samples = await backgroundSampler.sample(reset: first)
                guard !Task.isCancelled else { return }
                if !first {
                    let evaluatedAt = Date()
                    await MainActor.run { [weak self] in
                        guard let self, self.backgroundGeneration == generation else { return }
                        self.evaluateSamples(samples, now: evaluatedAt)
                    }
                }
                // 按规则最小检测周期动态拉长后台巡检间隔（上限 30s），并放宽 Timer Coalescing 容差以减少唤醒。
                let stepSeconds = first ? 1 : max(2, min(shouldContinue.minInterval, 30))
                let toleranceMs = first ? 50 : min(5_000, max(500, stepSeconds * 200))
                first = false
                do {
                    try await Task.sleep(for: .seconds(stepSeconds), tolerance: .milliseconds(toleranceMs))
                } catch {
                    return
                }
            }
            await MainActor.run { [weak self] in
                guard let self, self.backgroundGeneration == generation else { return }
                self.isBackgroundPolling = false
                self.backgroundTask = nil
            }
        }
    }

    private func persist() {
        let state = WatchdogPersistedState(isEnabled: isEnabled, rules: rules, events: events)
        WatchdogStore.save(state, to: storageURL)
    }
}
