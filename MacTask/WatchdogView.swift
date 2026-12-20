import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WatchdogView: View {
    @Bindable var watchdog: CPUWatchdogController
    let monitor: Monitor
    let query: String
    let onAddRule: () -> Void
    let onEditRule: (CPUWatchdogRule) -> Void

    @Environment(\.colorScheme) private var scheme

    private var filteredRules: [CPUWatchdogRule] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return watchdog.rules }
        return watchdog.rules.filter {
            $0.name.localizedCaseInsensitiveContains(term)
                || $0.targetSummary.localizedCaseInsensitiveContains(term)
                || $0.action.label.localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        let accent = Theme.watchdogAccent(for: scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                notificationBar(accent: accent)

                if filteredRules.isEmpty {
                    emptyState(accent: accent)
                } else {
                    VStack(spacing: 8) {
                        ForEach(filteredRules) { rule in
                            WatchdogRuleCard(
                                rule: rule,
                                runtime: watchdog.runtimeByRule[rule.id] ?? WatchdogRuleRuntime(),
                                globalEnabled: watchdog.isEnabled,
                                accent: accent,
                                onToggle: { enabled in watchdog.toggleRule(id: rule.id, enabled: enabled) },
                                onEdit: { onEditRule(rule) },
                                onResetBreaker: { watchdog.resetCircuitBreaker(id: rule.id) },
                                onDelete: { watchdog.deleteRule(id: rule.id) }
                            )
                        }
                    }
                }

                eventsSection(accent: accent)
            }
            .padding(18)
        }
        .task {
            await watchdog.refreshNotificationStatus()
        }
    }

    private func notificationBar(accent: Color) -> some View {
        let status = watchdog.notificationPermission
        let tint: Color =
            switch status {
            case .authorized: Theme.statusGood(for: scheme)
            case .denied: .orange
            case .notDetermined, .unavailableInUnbundledRun: .secondary
            }
        return HStack(spacing: 10) {
            Image(systemName: status == .authorized ? "bell.badge.fill" : "bell.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(status.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(notificationSubtitle(status))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if status == .notDetermined {
                pillButton("授权通知", symbol: "bell.fill", tint: accent) {
                    Task { await watchdog.requestNotificationPermission() }
                }
            } else if status == .denied {
                pillButton("打开通知设置", symbol: "gearshape.fill", tint: .orange) {
                    watchdog.openNotificationSettings()
                }
            } else if status == .authorized {
                pillButton("发送测试", symbol: "paperplane.fill", tint: nil) {
                    Task { await watchdog.sendTestNotification() }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
    }

    private func notificationSubtitle(_ status: NotificationPermissionStatus) -> String {
        switch status {
        case .authorized:
            return "规则触发结束、重启或熔断暂停时，将推送 macOS 原生系统通知"
        case .notDetermined:
            return "尚未向 macOS 申请通知权限，点击右侧授权以便后台触发时及时提醒"
        case .denied:
            return "系统设置中已禁用 MacTask 通知，可前往通知设置重新打开"
        case .unavailableInUnbundledRun:
            return "当前为未打包开发运行态，打包为 MacTask.app 后即可推送系统通知"
        }
    }

    private func emptyState(accent: Color) -> some View {
        VStack(spacing: 10) {
            IconBadge(symbol: "shield.lefthalf.filled", accent: accent, size: 42, iconSize: 19)
            Text(query.isEmpty ? "尚未添加 CPU 守护规则" : "没有匹配的守护规则")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            Text(
                query.isEmpty
                    ? "选取需要盯防的程序，设定 CPU 阈值与连续超标次数，自动执行结束或杀掉重启（名单外程序绝不误触）。"
                    : "尝试调整搜索关键词，或新建一条规则。"
            )
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            if query.isEmpty {
                Button(action: onAddRule) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                        Text("添加首条守护规则")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
    }

    private func eventsSection(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("触发记录")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                if !watchdog.events.isEmpty {
                    Text("\(watchdog.events.count)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Theme.wellFill(for: scheme), in: Capsule())
                }
                Spacer()
                if !watchdog.events.isEmpty {
                    Button("清空记录") {
                        watchdog.clearEvents()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                }
            }

            if watchdog.events.isEmpty {
                Text("暂无触发记录。当监控名单中的程序连续超过 CPU 阈值时，执行结果会记录在这里。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 6) {
                    ForEach(watchdog.events.prefix(20)) { event in
                        WatchdogEventRow(event: event, accent: accent)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func pillButton(_ title: String, symbol: String, tint: Color?, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                tint.map { $0.opacity(scheme == .dark ? 0.2 : 0.12) } ?? Theme.cardFill(for: scheme),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        tint.map { $0.opacity(0.32) } ?? Theme.subtleSeparator(for: scheme), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct WatchdogRuleCard: View {
    let rule: CPUWatchdogRule
    let runtime: WatchdogRuleRuntime
    let globalEnabled: Bool
    let accent: Color
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onResetBreaker: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    private var iconImage: NSImage? {
        if let appPath = rule.normalizedAppBundlePath, FileManager.default.fileExists(atPath: appPath) {
            return NSWorkspace.shared.icon(forFile: appPath)
        }
        if let exe = rule.executablePath, FileManager.default.fileExists(atPath: exe) {
            return NSWorkspace.shared.icon(forFile: exe)
        }
        return nil
    }

    var body: some View {
        let active = globalEnabled && rule.enabled && !runtime.circuitBroken
        let overThreshold = (runtime.lastObservedCPU ?? -1) >= rule.cpuThreshold
        let cpuColor: Color =
            overThreshold
            ? Theme.metricAccent(.cpu, level: .critical, scheme: scheme)
            : .secondary

        HStack(alignment: .center, spacing: 12) {
            if let icon = iconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 30, height: 30)
                    .opacity(rule.enabled ? 1 : 0.5)
            } else {
                IconBadge(
                    symbol: rule.targetKind == .application ? "app.fill" : "terminal.fill",
                    accent: rule.enabled ? accent : .secondary,
                    size: 30,
                    iconSize: 13
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(rule.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(rule.enabled ? .primary : .secondary)
                        .lineLimit(1)
                    MetricPillBadge(text: rule.action.shortLabel, accent: actionTint)
                    if rule.trimmedCustomRestartCommand != nil && rule.action == .killAndRestart {
                        MetricPillBadge(text: "自定义命令", accent: .teal)
                    }
                    if runtime.circuitBroken {
                        MetricPillBadge(text: "已熔断暂停", accent: .red)
                    } else if let cooldown = runtime.cooldownUntil, cooldown > Date() {
                        MetricPillBadge(text: "冷却中", accent: .orange)
                    }
                }

                Text(rule.conditionSummary)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 10) {
                    Text(rule.targetSummary)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if runtime.matchedProcessCount > 0 {
                        Text("匹配 \(runtime.matchedProcessCount) 个进程")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else if active {
                        Text("未运行")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    if runtime.consecutiveHits > 0 && active {
                        Text("连续超标 \(runtime.consecutiveHits)/\(rule.consecutiveChecks)")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(runtime.lastObservedCPU.map(percent) ?? "—")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(cpuColor)
                Text(rule.aggregation == .combinedApp ? "合计 CPU" : "峰值 CPU")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            .frame(minWidth: 62, alignment: .trailing)

            HStack(spacing: 6) {
                if runtime.circuitBroken {
                    Button("恢复") { onResetBreaker() }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.orange.opacity(scheme == .dark ? 0.18 : 0.12), in: Capsule())
                        .buttonStyle(.plain)
                }
                Button(action: onEdit) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Theme.wellFill(for: scheme), in: Circle())
                }
                .buttonStyle(.plain)
                .help("编辑规则")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Theme.wellFill(for: scheme), in: Circle())
                }
                .buttonStyle(.plain)
                .help("删除规则")

                Toggle(
                    "",
                    isOn: Binding(get: { rule.enabled }, set: { onToggle($0) })
                )
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            hovered ? Theme.hoverFill(for: scheme) : Theme.wellFill(for: scheme),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    runtime.circuitBroken
                        ? Color.red.opacity(0.38)
                        : (overThreshold && active
                            ? Color.orange.opacity(0.45) : Theme.subtleSeparator(for: scheme)),
                    lineWidth: 0.75
                )
        )
        .onHover { hovered = $0 }
    }

    private var actionTint: Color {
        switch rule.action {
        case .notifyOnly: .blue
        case .terminateGracefulThenForce: .orange
        case .forceKill: .red
        case .killAndRestart: accent
        }
    }
}

private struct WatchdogEventRow: View {
    let event: WatchdogEvent
    let accent: Color

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint: Color =
            switch event.outcome {
            case .succeeded: Theme.statusGood(for: scheme)
            case .notified: accent
            case .circuitBroken: .orange
            case .failed: .red
            }
        HStack(alignment: .center, spacing: 10) {
            MetricPillBadge(text: event.outcome.label, accent: tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.ruleName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(event.action.shortLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    if !event.affectedPIDs.isEmpty {
                        Text("PID \(event.affectedPIDs.prefix(3).map(String.init).joined(separator: ", "))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                Text(event.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Text(event.timestamp.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second()))
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private enum TimeInputUnit: String, CaseIterable {
    case minutes = "分钟"
    case seconds = "秒"

    var multiplier: Int {
        switch self {
        case .minutes: 60
        case .seconds: 1
        }
    }
}

struct WatchdogRuleEditorSheet: View {
    let initialRule: CPUWatchdogRule
    let isEditing: Bool
    let runningProcesses: [ProcessRow]
    let onSave: (CPUWatchdogRule) -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var rule: CPUWatchdogRule
    @State private var showProcessPicker = false
    @State private var pickerQuery = ""
    @State private var cpuThresholdText: String
    @State private var intervalUnit: TimeInputUnit
    @State private var intervalValueText: String
    @State private var consecutiveText: String
    @State private var gracefulTimeoutText: String
    @State private var cooldownUnit: TimeInputUnit
    @State private var cooldownValueText: String
    @State private var maxRestartsText: String

    init(
        initialRule: CPUWatchdogRule,
        isEditing: Bool,
        runningProcesses: [ProcessRow],
        onSave: @escaping (CPUWatchdogRule) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialRule = initialRule
        self.isEditing = isEditing
        self.runningProcesses = runningProcesses
        self.onSave = onSave
        self.onCancel = onCancel
        _rule = State(initialValue: initialRule)
        _cpuThresholdText = State(initialValue: String(Int(initialRule.cpuThreshold.rounded())))

        if initialRule.checkIntervalSeconds >= 60 && initialRule.checkIntervalSeconds % 60 == 0 {
            _intervalUnit = State(initialValue: .minutes)
            _intervalValueText = State(initialValue: String(initialRule.checkIntervalSeconds / 60))
        } else {
            _intervalUnit = State(initialValue: .seconds)
            _intervalValueText = State(initialValue: String(initialRule.checkIntervalSeconds))
        }
        _consecutiveText = State(initialValue: String(initialRule.consecutiveChecks))
        _gracefulTimeoutText = State(initialValue: String(initialRule.gracefulTimeoutSeconds))

        if initialRule.cooldownSeconds >= 60 && initialRule.cooldownSeconds % 60 == 0 {
            _cooldownUnit = State(initialValue: .minutes)
            _cooldownValueText = State(initialValue: String(initialRule.cooldownSeconds / 60))
        } else {
            _cooldownUnit = State(initialValue: .seconds)
            _cooldownValueText = State(initialValue: String(initialRule.cooldownSeconds))
        }
        _maxRestartsText = State(initialValue: String(initialRule.maxRestartsPerWindow))
    }

    private var coreCount: Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    private var canSave: Bool {
        let hasName = !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasName else { return false }
        switch rule.targetKind {
        case .application:
            return rule.normalizedAppBundlePath != nil
                || !(rule.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                || rule.normalizedExecutablePath != nil
        case .executable:
            return rule.normalizedExecutablePath != nil
                || !rule.processNameHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        let accent = Theme.watchdogAccent(for: scheme)
        VStack(spacing: 0) {
            HStack {
                IconBadge(symbol: "shield.lefthalf.filled", accent: accent, size: 28, iconSize: 13)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isEditing ? "编辑 CPU 守护规则" : "新建 CPU 守护规则")
                        .font(.system(size: 14, weight: .bold))
                    Text("仅对选定目标生效；当前机器共 \(coreCount) 个逻辑核心（单核满载为 100%）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    targetSection(accent: accent)
                    thresholdSection
                    actionSection
                    guardrailSection
                }
                .padding(18)
            }

            Divider()

            HStack {
                Toggle("保存后立即启用", isOn: $rule.enabled)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.escape, modifiers: [])
                Button(isEditing ? "保存修改" : "添加规则") {
                    syncNumericFieldsToRule()
                    onSave(rule.sanitized())
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 556, height: 610)
    }

    private func targetSection(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("目标程序")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    pickApplicationPanel()
                } label: {
                    Label("选择 .app 应用…", systemImage: "app.badge")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    showProcessPicker.toggle()
                } label: {
                    Label(showProcessPicker ? "收起运行列表" : "从当前进程选取", systemImage: "list.bullet")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if showProcessPicker {
                runningProcessPicker(accent: accent)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("规则名称")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    TextField("例如：Google Chrome / node worker", text: $rule.name)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("匹配方式")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    Picker("", selection: $rule.targetKind) {
                        ForEach(WatchdogTargetKind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if rule.targetKind == .application {
                    GridRow {
                        Text(".app 路径")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)
                        TextField(
                            "/Applications/Example.app",
                            text: Binding(
                                get: { rule.appBundlePath ?? "" },
                                set: { rule.appBundlePath = $0.isEmpty ? nil : $0 }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    }
                } else {
                    GridRow {
                        Text("程序路径")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)
                        TextField(
                            "/opt/homebrew/bin/node",
                            text: Binding(
                                get: { rule.executablePath ?? "" },
                                set: { rule.executablePath = $0.isEmpty ? nil : $0 }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func runningProcessPicker(accent: Color) -> some View {
        let candidates = WatchdogPickerCandidate.build(from: runningProcesses, query: pickerQuery)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("筛选运行中的进程名、PID 或路径…", text: $pickerQuery)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                Text("按名称排序 · 共 \(candidates.count) 项")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            ScrollView {
                LazyVStack(spacing: 3) {
                    if candidates.isEmpty {
                        Text("没有匹配的运行中进程")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        ForEach(candidates) { item in
                            Button {
                                applyProcessSelection(item.representativeRow)
                                showProcessPicker = false
                            } label: {
                                HStack(spacing: 7) {
                                    if let icon = candidateIcon(item) {
                                        Image(nsImage: icon)
                                            .resizable()
                                            .interpolation(.high)
                                            .frame(width: 16, height: 16)
                                    }
                                    Text(item.displayName)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(
                                        item.processCount > 1
                                            ? "\(item.processCount) 个进程 · PID \(String(item.representativeRow.id.pid))"
                                            : "PID \(String(item.representativeRow.id.pid))"
                                    )
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(item.peakCPU.map(percent) ?? "—")
                                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            Theme.processCPUAccent(for: item.peakCPU, scheme: scheme) ?? .secondary
                                        )
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Theme.cardFill(for: scheme), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .help(item.targetPath)
                        }
                    }
                }
            }
            .frame(height: 176)
        }
        .padding(8)
        .background(Theme.windowCanvas(for: scheme), in: RoundedRectangle(cornerRadius: 8))
    }

    private func candidateIcon(_ item: WatchdogPickerCandidate) -> NSImage? {
        if item.isApplication, FileManager.default.fileExists(atPath: item.targetPath) {
            return NSWorkspace.shared.icon(forFile: item.targetPath)
        }
        return appIcon(item.representativeRow.id)
    }

    private var thresholdSection: some View {
        let previewDuration = CPUWatchdogRule.formatDuration(
            max(1, parsedInt(consecutiveText, fallback: rule.consecutiveChecks))
                * max(1, parsedInt(intervalValueText, fallback: 1) * intervalUnit.multiplier)
        )
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("触发条件")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                HStack(spacing: 4) {
                    presetChip("1分×30次") {
                        applySchedulePreset(interval: 1, unit: .minutes, count: 30)
                    }
                    presetChip("1分×10次") {
                        applySchedulePreset(interval: 1, unit: .minutes, count: 10)
                    }
                    presetChip("30秒×10次") {
                        applySchedulePreset(interval: 30, unit: .seconds, count: 10)
                    }
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("CPU 阈值")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    HStack(spacing: 6) {
                        numericInputField(text: $cpuThresholdText, width: 64, placeholder: "100") { digits in
                            if let val = Int(digits) { rule.cpuThreshold = Double(val) }
                        }
                        Text("%")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("单核 100%，多线程可超过 100%")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                GridRow {
                    Text("检测节拍")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("每")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            numericInputField(text: $intervalValueText, width: 54, placeholder: "1") { digits in
                                if let val = Int(digits), val > 0 {
                                    rule.checkIntervalSeconds = val * intervalUnit.multiplier
                                }
                            }
                            Picker("", selection: $intervalUnit) {
                                ForEach(TimeInputUnit.allCases, id: \.self) { unit in
                                    Text(unit.rawValue).tag(unit)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 68)
                            .onChange(of: intervalUnit) { _, nextUnit in
                                if let val = Int(intervalValueText), val > 0 {
                                    rule.checkIntervalSeconds = val * nextUnit.multiplier
                                }
                            }

                            Text("连续")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 6)
                            numericInputField(text: $consecutiveText, width: 54, placeholder: "30") { digits in
                                if let val = Int(digits), val > 0 {
                                    rule.consecutiveChecks = val
                                }
                            }
                            Text("次")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Text("持续超标约 \(previewDuration) 后触发（中途回落至阈值以下自动清零重计）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                GridRow {
                    Text("统计口径")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 3) {
                        Picker("", selection: $rule.aggregation) {
                            ForEach(WatchdogAggregationMode.allCases, id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(
                            rule.aggregation == .singleProcess
                                ? "任一匹配进程 CPU 超过阈值即计入连续超标（默认）"
                                : "将该应用下所有匹配进程（含 Helper 子进程）的 CPU 相加后判断是否超标"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("触发动作")
                .font(.system(size: 12.5, weight: .semibold))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("执行动作")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    Picker("", selection: $rule.action) {
                        ForEach(WatchdogAction.allCases, id: \.self) { action in
                            Text(action.label).tag(action)
                        }
                    }
                    .labelsHidden()
                }

                if rule.action == .killAndRestart {
                    GridRow {
                        Text("重启说明")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)
                        Text(rule.restartHint)
                            .font(.system(size: 11))
                            .foregroundStyle(rule.canAutoRestart ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    GridRow {
                        Text("自定义命令")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 3) {
                            TextField(
                                "高级选项（可选）：留空则自动重启 .app，例如 /opt/homebrew/bin/node ~/server.js",
                                text: $rule.customRestartCommand
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            Text("填写后将优先通过 /bin/zsh -lc 在后台执行该命令重启（适用于命令行程序或自定义参数启动）。")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    if rule.trimmedCustomRestartCommand == nil && rule.targetKind == .application {
                        GridRow {
                            Text("")
                                .frame(width: 84)
                            Toggle("后台静默重启（不抢占当前窗口焦点）", isOn: $rule.relaunchInBackground)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 11.5))
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var guardrailSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("安全护栏与提醒")
                .font(.system(size: 12.5, weight: .semibold))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                if rule.action == .terminateGracefulThenForce || rule.action == .killAndRestart {
                    GridRow {
                        Text("退出等待")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)
                        HStack(spacing: 6) {
                            Text("优雅退出最多等")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            numericInputField(text: $gracefulTimeoutText, width: 46, placeholder: "5") { digits in
                                if let val = Int(digits), val > 0 { rule.gracefulTimeoutSeconds = val }
                            }
                            Text("秒，超时后自动强杀")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    Text("触发冷却")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    HStack(spacing: 6) {
                        Text("触发后冷却")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        numericInputField(text: $cooldownValueText, width: 52, placeholder: "5") { digits in
                            if let val = Int(digits), val > 0 {
                                rule.cooldownSeconds = val * cooldownUnit.multiplier
                            }
                        }
                        Picker("", selection: $cooldownUnit) {
                            ForEach(TimeInputUnit.allCases, id: \.self) { unit in
                                Text(unit.rawValue).tag(unit)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 68)
                        .onChange(of: cooldownUnit) { _, nextUnit in
                            if let val = Int(cooldownValueText), val > 0 {
                                rule.cooldownSeconds = val * nextUnit.multiplier
                            }
                        }
                        Text("内不重复执行")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                if rule.action == .killAndRestart {
                    GridRow {
                        Text("熔断上限")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)
                        HStack(spacing: 6) {
                            Text("10 分钟内最多重启")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            numericInputField(text: $maxRestartsText, width: 46, placeholder: "3") { digits in
                                if let val = Int(digits), val > 0 { rule.maxRestartsPerWindow = val }
                            }
                            Text("次，超出自动熔断")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    Text("系统通知")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    Toggle("触发规则或熔断时发送 macOS 系统通知", isOn: $rule.sendSystemNotification)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                }
            }
        }
        .padding(12)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func numericInputField(
        text: Binding<String>,
        width: CGFloat,
        placeholder: String,
        onDigits: @escaping (String) -> Void
    ) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(width: width)
            .onChange(of: text.wrappedValue) { _, newValue in
                let filtered = newValue.filter(\.isNumber)
                if filtered != newValue {
                    text.wrappedValue = filtered
                }
                if !filtered.isEmpty {
                    onDigits(filtered)
                }
            }
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Theme.cardFill(for: scheme), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private func applySchedulePreset(interval: Int, unit: TimeInputUnit, count: Int) {
        intervalUnit = unit
        intervalValueText = String(interval)
        consecutiveText = String(count)
        rule.checkIntervalSeconds = interval * unit.multiplier
        rule.consecutiveChecks = count
    }

    private func parsedInt(_ text: String, fallback: Int) -> Int {
        if let val = Int(text), val > 0 { return val }
        return fallback
    }

    private func syncNumericFieldsToRule() {
        rule.cpuThreshold = Double(parsedInt(cpuThresholdText, fallback: Int(rule.cpuThreshold.rounded())))
        rule.checkIntervalSeconds =
            parsedInt(intervalValueText, fallback: 1) * intervalUnit.multiplier
        rule.consecutiveChecks = parsedInt(consecutiveText, fallback: rule.consecutiveChecks)
        rule.gracefulTimeoutSeconds = parsedInt(gracefulTimeoutText, fallback: rule.gracefulTimeoutSeconds)
        rule.cooldownSeconds =
            parsedInt(cooldownValueText, fallback: 5) * cooldownUnit.multiplier
        rule.maxRestartsPerWindow = parsedInt(maxRestartsText, fallback: rule.maxRestartsPerWindow)
    }

    private func pickApplicationPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要监控的应用程序"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            let draft = CPUWatchdogRule.draft(fromAppURL: url)
            rule.name = draft.name
            rule.targetKind = .application
            rule.bundleIdentifier = draft.bundleIdentifier
            rule.appBundlePath = draft.appBundlePath
            rule.executablePath = draft.executablePath
            rule.processNameHint = draft.processNameHint
        }
    }

    private func applyProcessSelection(_ row: ProcessRow) {
        let detail = ProcessInspector.inspect(pid: row.id.pid, fallbackName: row.name)
        var draft = CPUWatchdogRule.draft(from: detail)
        // 若进程在点选瞬间刚好退出导致 inspect 读不到路径，回退沿用快照已知的 executablePath。
        if draft.appBundlePath == nil, draft.executablePath == nil, let fallbackExe = row.executablePath {
            let revealed = InspectorFormat.revealPath(from: fallbackExe)
            if revealed.hasSuffix(".app") {
                draft.targetKind = .application
                draft.appBundlePath = revealed
                draft.executablePath = fallbackExe
                let appName = URL(fileURLWithPath: revealed).deletingPathExtension().lastPathComponent
                if !appName.isEmpty { draft.name = appName }
                draft.action = .killAndRestart
            } else {
                draft.targetKind = .executable
                draft.executablePath = fallbackExe
                draft.action = .terminateGracefulThenForce
            }
        }
        rule.name = draft.name
        rule.targetKind = draft.targetKind
        rule.bundleIdentifier = draft.bundleIdentifier
        rule.appBundlePath = draft.appBundlePath
        rule.executablePath = draft.executablePath
        rule.processNameHint = draft.processNameHint
        if !isEditing {
            rule.action = draft.action
        }
    }
}
