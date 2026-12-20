import AppKit
import SwiftUI

struct ProcessDetailDrawer: View {
    let detail: ProcessDetail
    let processRow: ProcessRow?
    let networkRow: ProcessNetworkRow?
    let virtualTraffic: Bool
    let accent: Color
    let onLocateProcess: (() -> Void)?
    var onAddToWatchdog: (() -> Void)? = nil
    let onTerminate: (ProcessTerminationTarget, ProcessTerminationMode) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var copiedLabel: String?
    @State private var pendingTermination: ProcessTerminationTarget?

    var body: some View {
        let downColor = Theme.downloadColor(for: scheme)
        let upColor = Theme.uploadColor(for: scheme)

        VStack(alignment: .leading, spacing: 10) {
            // 第一行：身份与快捷操作
            HStack(spacing: 10) {
                if let icon = appIcon(pid: detail.pid, processID: processRow?.id ?? networkRow?.processID) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                }

                HStack(spacing: 6) {
                    Text(detail.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("PID \(detail.pid)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.wellFill(for: scheme), in: Capsule())
                    if let arch = detail.architecture {
                        MetricPillBadge(text: arch, accent: accent)
                    }
                    if virtualTraffic {
                        MetricPillBadge(text: "虚拟隧道", accent: .orange)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    if let onLocateProcess {
                        drawerAction("定位进程", symbol: "scope", tint: accent, action: onLocateProcess)
                    }
                    if let revealPath = detail.revealPath {
                        drawerAction("访达", symbol: "arrow.up.forward.square", tint: nil) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: revealPath)])
                        }
                        .help("在访达中显示")
                    }
                    if let exePath = detail.executablePath {
                        drawerAction(
                            copiedLabel == "path" ? "已复制" : "复制路径",
                            symbol: copiedLabel == "path" ? "checkmark" : "doc.on.doc",
                            tint: copiedLabel == "path" ? Theme.statusGood(for: scheme) : nil
                        ) {
                            copyToPasteboard(exePath, tag: "path")
                        }
                    }
                    drawerAction(
                        copiedLabel == "pid" ? "已复制" : "复制 PID",
                        symbol: copiedLabel == "pid" ? "checkmark" : "number",
                        tint: copiedLabel == "pid" ? Theme.statusGood(for: scheme) : nil
                    ) {
                        copyToPasteboard(String(detail.pid), tag: "pid")
                    }
                    if let onAddToWatchdog {
                        drawerAction(
                            "加入守护",
                            symbol: "shield.lefthalf.filled",
                            tint: detail.canTerminate ? Theme.watchdogAccent(for: scheme) : nil,
                            action: onAddToWatchdog
                        )
                        .disabled(!detail.canTerminate)
                        .opacity(detail.canTerminate ? 1 : 0.45)
                        .help(detail.terminationBlockReason ?? "为该程序创建 CPU 超标守护规则")
                    }
                    let dangerTint = Theme.metricAccent(.cpu, level: .critical, scheme: scheme)
                    drawerAction(
                        "结束进程",
                        symbol: "xmark.octagon.fill",
                        tint: detail.canTerminate ? dangerTint : nil
                    ) {
                        pendingTermination = ProcessTerminationTarget(
                            pid: detail.pid,
                            name: detail.name,
                            expectedStartMicros: processRow?.id.start ?? networkRow?.processID?.start
                                ?? detail.startMicros
                        )
                    }
                    .disabled(!detail.canTerminate)
                    .opacity(detail.canTerminate ? 1 : 0.45)
                    .help(detail.terminationBlockReason ?? "结束或强制退出该进程")
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Theme.wellFill(for: scheme), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("收起详情（Esc）")
                }
            }

            // 第二行：核心指标条
            HStack(spacing: 8) {
                if let networkRow {
                    statTile(
                        title: "实时下载",
                        value: NetworkSpeed.format(networkRow.downloadRate),
                        tint: networkRow.downloadRate >= 1024 ? downColor : nil
                    )
                    statTile(
                        title: "实时上传",
                        value: NetworkSpeed.format(networkRow.uploadRate),
                        tint: networkRow.uploadRate >= 1024 ? upColor : nil
                    )
                    statTile(
                        title: "本次累计",
                        value:
                            "↓\(formattedTrafficBytes(networkRow.sessionDownload)) · ↑\(formattedTrafficBytes(networkRow.sessionUpload))"
                    )
                    statTile(
                        title: "CPU / 内存",
                        value:
                            "\(processRow?.cpu.map(percent) ?? "—") · \(processRow?.memory?.memorySize ?? "—")"
                    )
                    statTile(
                        title: "线程 / 运行",
                        value: threadsAndUptime
                    )
                } else {
                    statTile(
                        title: "实时 CPU",
                        value: processRow?.cpu.map(percent) ?? "—",
                        tint: Theme.processCPUAccent(for: processRow?.cpu, scheme: scheme)
                    )
                    statTile(
                        title: "实时功耗",
                        value: processRow?.energyWatts.map(EnergyFormat.processWatts) ?? "—",
                        tint: Theme.processEnergyAccent(for: processRow?.energyWatts, scheme: scheme)
                    )
                    statTile(
                        title: "物理内存",
                        value: processRow?.memory?.memorySize ?? "—"
                    )
                    statTile(
                        title: "线程 / 运行",
                        value: threadsAndUptime
                    )
                    statTile(
                        title: "累计磁盘读写",
                        value: diskIOText
                    )
                }
            }

            // 第三行：元信息 + 路径/命令
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    if let user = detail.userName {
                        metaItem(label: "用户", value: user)
                    }
                    if let ppid = detail.parentPID {
                        let parentDesc = detail.parentName.map { "\($0) (\(ppid))" } ?? "\(ppid)"
                        metaItem(label: "父进程", value: parentDesc)
                    }
                    if let cpuTime = detail.cpuTimeSeconds {
                        metaItem(label: "累计 CPU", value: InspectorFormat.duration(cpuTime))
                    }
                    if let h1 = processRow?.energy1hJoules {
                        metaItem(label: "1h能耗", value: EnergyFormat.wattHours(fromJoules: h1))
                    }
                    if let joules = detail.energyJoules, joules > 0 {
                        metaItem(label: "启动至今能耗", value: EnergyFormat.wattHours(fromJoules: joules))
                    }
                    if let wakeups = detail.idleWakeups, wakeups > 0 {
                        metaItem(label: "累计唤醒", value: "\(wakeups)")
                    }
                    if let started = detail.startedAt {
                        metaItem(
                            label: "启动时间",
                            value: started.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                        )
                    }
                    if detail.permissionLimited {
                        Text("系统受限进程，仅显示公开基础信息")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                    }
                    Spacer(minLength: 0)
                }

                if let exePath = detail.executablePath {
                    HStack(spacing: 5) {
                        Text("路径")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                        Text(StorageScanEngine.shortDisplayPath(exePath))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(exePath)
                    }
                }
                if let cmd = detail.commandLine, cmd != detail.executablePath {
                    HStack(spacing: 5) {
                        Text("命令")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                        Text(cmd)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                            .help(cmd)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.windowCanvas(for: scheme).opacity(scheme == .dark ? 0.65 : 0.72))
        .alert(
            "结束进程「\(pendingTermination?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingTermination != nil },
                set: { if !$0 { pendingTermination = nil } }
            ),
            presenting: pendingTermination
        ) { target in
            Button("正常退出") {
                pendingTermination = nil
                onTerminate(target, .graceful)
            }
            Button("强制结束", role: .destructive) {
                pendingTermination = nil
                onTerminate(target, .force)
            }
            Button("取消", role: .cancel) {
                pendingTermination = nil
            }
        } message: { target in
            Text("PID \(target.pid) · 「正常退出」会请求进程安全保存后退出；若进程无响应，可选择「强制结束」（未保存数据可能丢失）。")
        }
    }

    private var uptimeText: String {
        guard let started = detail.startedAt else { return "—" }
        return InspectorFormat.duration(Date().timeIntervalSince(started))
    }

    private var threadsAndUptime: String {
        let threads = detail.threadCount.map { "\($0) 线程" } ?? "—"
        guard let started = detail.startedAt else { return threads }
        return "\(threads) · \(InspectorFormat.duration(Date().timeIntervalSince(started)))"
    }

    private var diskIOText: String {
        guard let read = detail.diskReadBytes, let write = detail.diskWriteBytes else { return "—" }
        return "读 \(formattedTrafficBytes(read)) · 写 \(formattedTrafficBytes(write))"
    }

    private func statTile(title: String, value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint ?? .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.cardFill(for: scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
    }

    private func metaItem(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.tertiary)
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.system(size: 10.5))
        .lineLimit(1)
    }

    private func drawerAction(_ title: String, symbol: String, tint: Color?, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                tint.map { $0.opacity(scheme == .dark ? 0.2 : 0.12) } ?? Theme.wellFill(for: scheme),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }

    private func copyToPasteboard(_ text: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedLabel = tag
        Task {
            try? await Task.sleep(for: .milliseconds(1200))
            if copiedLabel == tag { copiedLabel = nil }
        }
    }
}

struct StorageDetailDrawer: View {
    let detail: StorageDetail
    let shareFraction: Double?
    var deleteContext: StorageDeleteGuard.ValidationContext? = nil
    let onDrillDown: (() -> Void)?
    let onAuthorize: (() -> Void)?
    var onDelete: (() -> Void)? = nil
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var copiedPath = false

    var body: some View {
        let entry = detail.entry
        let accent = Color(hex: entry.accentHex)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let path = entry.path {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                } else {
                    IconBadge(symbol: entry.symbol, accent: accent, size: 28, iconSize: 13)
                }

                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    MetricPillBadge(text: kindLabel, accent: entry.accessDenied ? .orange : accent)
                    if entry.categoryName != entry.name {
                        Text(entry.categoryName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.wellFill(for: scheme), in: Capsule())
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if let onAuthorize, entry.accessDenied {
                        actionPill("前往授权", symbol: "lock.shield.fill", tint: .orange, action: onAuthorize)
                    }
                    if let onDrillDown, entry.canDrillDown {
                        actionPill("进入目录", symbol: "folder.fill", tint: accent, action: onDrillDown)
                    }
                    if let path = entry.path {
                        actionPill("访达中显示", symbol: "arrow.up.forward.square", tint: nil) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                        actionPill(
                            copiedPath ? "已复制" : "复制路径",
                            symbol: copiedPath ? "checkmark" : "doc.on.doc",
                            tint: copiedPath ? Theme.statusGood(for: scheme) : nil
                        ) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(path, forType: .string)
                            copiedPath = true
                            Task {
                                try? await Task.sleep(for: .milliseconds(1200))
                                copiedPath = false
                            }
                        }
                        if let onDelete {
                            let eligibility =
                                if let deleteContext {
                                    StorageDeleteGuard.validateDeletion(path: path, context: deleteContext)
                                } else {
                                    StorageDeleteGuard.validateDeletion(path: path)
                                }
                            let dangerTint = Theme.metricAccent(.cpu, level: .critical, scheme: scheme)
                            actionPill(
                                "删除…",
                                symbol: "trash.fill",
                                tint: eligibility.isAllowed ? dangerTint : nil,
                                action: onDelete
                            )
                            .disabled(!eligibility.isAllowed)
                            .opacity(eligibility.isAllowed ? 1 : 0.45)
                            .help(eligibility.reason ?? "移入废纸篓或直接彻底删除")
                        }
                    }
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Theme.wellFill(for: scheme), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("收起详情")
                }
            }

            HStack(spacing: 8) {
                statTile(title: "实际占用", value: entry.accessDenied ? "需磁盘权限" : entry.size.storageSize)
                statTile(
                    title: "当前占比",
                    value: entry.accessDenied
                        ? "—"
                        : (shareFraction.map { String(format: "%.1f%%", $0 * 100) } ?? "—")
                )
                statTile(
                    title: "直接子项",
                    value: detail.directChildCount.map { "\($0) 项" } ?? (entry.isPackage ? "应用/包整体" : "—")
                )
                statTile(
                    title: "创建时间",
                    value: detail.createdAt.map {
                        $0.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
                    } ?? "—"
                )
                statTile(
                    title: "最近修改",
                    value: detail.modifiedAt.map {
                        $0.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
                    } ?? "—"
                )
            }

            HStack(spacing: 5) {
                Text(entry.path != nil ? "路径" : "说明")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text(entry.path.map { StorageScanEngine.shortDisplayPath($0) } ?? entry.subtitle)
                    .font(.system(size: 11, design: entry.path != nil ? .monospaced : .default))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(entry.path ?? entry.subtitle)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.windowCanvas(for: scheme).opacity(scheme == .dark ? 0.65 : 0.72))
    }

    private var kindLabel: String {
        if detail.entry.accessDenied { return "需授权" }
        if detail.entry.isPackage { return "应用/包" }
        if detail.entry.path == nil && detail.entry.isDirectory { return "聚合分类" }
        if detail.entry.isDirectory { return "文件夹" }
        if detail.entry.path == nil { return "系统汇总" }
        return "文件"
    }

    private func statTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.cardFill(for: scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
    }

    private func actionPill(_ title: String, symbol: String, tint: Color?, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                tint.map { $0.opacity(scheme == .dark ? 0.2 : 0.12) } ?? Theme.wellFill(for: scheme),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}
