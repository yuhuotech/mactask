import AppKit
import SwiftUI

private enum MenuTopMode: String, CaseIterable {
    case cpu = "CPU"
    case energy1h = "1h"
    case energyCycle = "本轮"
}

private enum UpdateBannerLayoutKind: Equatable {
    case idle, checking, upToDate, available, downloading, verifying, installing
    case failed(String)

    init(_ state: Updater.State) {
        switch state {
        case .idle: self = .idle
        case .checking: self = .checking
        case .upToDate: self = .upToDate
        case .available: self = .available
        case .downloading: self = .downloading
        case .verifying: self = .verifying
        case .installing: self = .installing
        case .failed(let message): self = .failed(message)
        }
    }
}

struct MenuPanel: View {
    let monitor: Monitor
    let updater: Updater
    var watchdog: CPUWatchdogController?
    let onOpenMain: () -> Void
    var onLayoutNeeded: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var hoverCheckUpdate = false
    @State private var hoverOpenMain = false
    @State private var hoverQuit = false

    var body: some View {
        let showWatchdog = watchdog.map { $0.isActivelyMonitoring || $0.latestEvent != nil } == true
        let bannerKind = UpdateBannerLayoutKind(updater.state)
        VStack(alignment: .leading, spacing: 10) {
            header
            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(height: 0.75)
            MenuHeroResourcesSection(monitor: monitor, onOpenMain: onOpenMain)
            HStack(spacing: 8) {
                MenuDualCardTile(
                    accent: Theme.networkAccent(for: scheme),
                    helpText: "在主窗口查看应用实时网速排行",
                    action: {
                        monitor.selectSection(.network)
                        onOpenMain()
                    },
                    content: {
                        MenuNetworkCompactCard(monitor: monitor)
                    }
                )

                MenuEnergyDualCard(monitor: monitor, onOpenMain: onOpenMain)
            }
            .fixedSize(horizontal: false, vertical: true)
            MenuTopProcessesSection(monitor: monitor, onOpenMain: onOpenMain, onLayoutNeeded: onLayoutNeeded)
            if let watchdog, showWatchdog {
                watchdogStrip(watchdog: watchdog)
            }
            MenuWarningsSection(monitor: monitor, onWarningsChange: onLayoutNeeded)
            UpdateBanner(updater: updater)
            footer
        }
        .padding(14)
        .frame(width: 356)
        .background(Theme.windowCanvas(for: scheme).opacity(scheme == .dark ? 0.92 : 0.95))
        .onChange(of: showWatchdog) { _, _ in onLayoutNeeded?() }
        .onChange(of: bannerKind) { _, _ in onLayoutNeeded?() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            }
            Text("MacTask")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.primary)
            Text("v\(updater.currentVersion.description)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.wellFill(for: scheme), in: Capsule())
            Spacer(minLength: 4)
            Button {
                Task { await updater.checkForUpdates(userInitiated: true) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("检查更新")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(hoverCheckUpdate ? .primary : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    hoverCheckUpdate
                        ? Theme.popoverCardFill(for: scheme) : Theme.popoverCardFill(for: scheme).opacity(0.75),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Theme.cardStroke(for: scheme), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .disabled(updater.state.isBusy)
            .onHover { hoverCheckUpdate = $0 }
        }
    }

    private func watchdogStrip(watchdog: CPUWatchdogController) -> some View {
        let accent = Theme.watchdogAccent(for: scheme)
        let title: String = {
            if let latest = watchdog.latestEvent,
                Date().timeIntervalSince(latest.timestamp) < 300
            {
                return "\(latest.ruleName) · \(latest.outcome.label)"
            }
            return "CPU 守护中 · \(watchdog.enabledRuleCount) 条规则"
        }()
        return Button {
            monitor.selectSection(.watchdog)
            onOpenMain()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("管理")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                Theme.popoverCardFill(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(accent.opacity(0.24), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .help("在主窗口查看和管理 CPU 守护规则")
    }

    private var footer: some View {
        let primaryAccent = Theme.metricAccent(.cpu, scheme: scheme)
        return HStack(spacing: 8) {
            Button(action: onOpenMain) {
                HStack(spacing: 5) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 11, weight: .semibold))
                    Text("打开主窗口")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(primaryAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7.5)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.popoverCardFill(for: scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    primaryAccent.opacity(
                                        hoverOpenMain
                                            ? (scheme == .dark ? 0.24 : 0.14)
                                            : (scheme == .dark ? 0.14 : 0.08)
                                    )
                                )
                        )
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(primaryAccent.opacity(hoverOpenMain ? 0.42 : 0.24), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .onHover { hoverOpenMain = $0 }

            Button {
                NSApp.terminate(nil)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "power")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("退出")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(hoverQuit ? Color.red : .secondary)
                .padding(.horizontal, 13)
                .padding(.vertical, 7.5)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.popoverCardFill(for: scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(hoverQuit ? Color.red.opacity(scheme == .dark ? 0.18 : 0.09) : .clear)
                        )
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            hoverQuit ? Color.red.opacity(0.34) : Theme.cardStroke(for: scheme),
                            lineWidth: 0.5
                        )
                )
            }
            .buttonStyle(.plain)
            .onHover { hoverQuit = $0 }
        }
        .padding(.top, 2)
    }
}

private struct MenuHeroResourcesSection: View {
    let monitor: Monitor
    let onOpenMain: () -> Void

    var body: some View {
        let snapshot = monitor.panelSnapshot
        HStack(spacing: 8) {
            MenuRingTile(
                resource: .cpu,
                snapshot: snapshot,
                action: {
                    monitor.selectSection(.cpu)
                    onOpenMain()
                }
            )
            MenuRingTile(
                resource: .memory,
                snapshot: snapshot,
                action: {
                    monitor.selectSection(.memory)
                    onOpenMain()
                }
            )
            MenuRingTile(
                resource: .disk,
                snapshot: snapshot,
                action: {
                    monitor.selectSection(.storage)
                    onOpenMain()
                }
            )
        }
    }
}

private struct MenuEnergyDualCard: View {
    let monitor: Monitor
    let onOpenMain: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let energy = monitor.panelSnapshot.energy
        let energyHelpText: String = {
            if let detail = energy?.battery?.estimatedRuntime?.tooltipDetail {
                return "\(detail)\n点击在主窗口查看整机功率与 1h 累计能耗"
            }
            return "在主窗口查看整机功率与 1h 累计能耗"
        }()

        MenuDualCardTile(
            accent: Theme.energyAccent(level: energy?.loadLevel ?? .normal, scheme: scheme),
            helpText: energyHelpText,
            action: {
                monitor.selectSection(.energy)
                onOpenMain()
            },
            content: {
                EnergyMenuCard(reading: energy)
            }
        )
    }
}

private struct MenuTopProcessesSection: View {
    // 5 行进程槽位（每行 27pt）+ 4 个 2pt 间距 = 143pt，保持空态与满行同高避免首帧高度跳动。
    private static let rowsMinHeight: CGFloat = 143

    let monitor: Monitor
    let onOpenMain: () -> Void
    var onLayoutNeeded: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var topMode: MenuTopMode = .cpu

    var body: some View {
        let snapshot = monitor.panelSnapshot
        let accent =
            topMode == .cpu
            ? Theme.metricAccent(.cpu, scheme: scheme)
            : Theme.energyAccent(level: .normal, scheme: scheme)
        let rows: [ProcessRow] =
            switch topMode {
            case .cpu: snapshot.top
            case .energy1h: snapshot.topEnergy
            case .energyCycle: snapshot.topEnergyCycle
            }
        let sectionTitle: String =
            switch topMode {
            case .cpu: "CPU 占用最高"
            case .energy1h: "1h能耗最高"
            case .energyCycle: "本轮能耗最高"
            }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                IconBadge(
                    symbol: topMode == .cpu ? "flame.fill" : "bolt.fill",
                    accent: accent,
                    size: 20,
                    iconSize: 10
                )
                Text(sectionTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .help(
                        topMode == .energyCycle
                            ? (snapshot.energyCycleSummary?.columnTooltip ?? "按本轮动态能耗排行")
                            : sectionTitle
                    )
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(MenuTopMode.allCases, id: \.self) { mode in
                        let selected = topMode == mode
                        let modeAccent =
                            mode == .cpu
                            ? Theme.metricAccent(.cpu, scheme: scheme)
                            : Theme.energyAccent(level: .normal, scheme: scheme)
                        Button {
                            topMode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? modeAccent : .secondary)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2.5)
                                .background(
                                    selected ? modeAccent.opacity(scheme == .dark ? 0.22 : 0.13) : .clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Theme.wellFill(for: scheme), in: Capsule())
            }

            VStack(spacing: 2) {
                if let error = snapshot.processError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: Self.rowsMinHeight, alignment: .center)
                } else if rows.isEmpty {
                    HStack(spacing: 6) {
                        if snapshot.cpu == nil {
                            ProgressView().controlSize(.small)
                        }
                        Text(snapshot.cpu == nil ? "正在采集进程…" : "暂无可读进程")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: Self.rowsMinHeight, alignment: .center)
                } else {
                    // 按固定槽位索引就地更新前 5 行，避免进程名次波动时反复销毁重建 Button/HoverResponder/Meter 视图节点。
                    ForEach(0..<rows.count, id: \.self) { index in
                        let row = rows[index]
                        MenuProcessRow(row: row, mode: topMode, cycleSummary: snapshot.energyCycleSummary) {
                            switch topMode {
                            case .cpu:
                                monitor.locate(row, preferEnergy: false)
                            case .energy1h:
                                monitor.locate(row, preferEnergy: true, energyColumn: .energy1h)
                            case .energyCycle:
                                monitor.locate(row, preferEnergy: true, energyColumn: .cycle)
                            }
                            onOpenMain()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.rowsMinHeight, alignment: .topLeading)
        }
        .popoverSectionStyle(padding: 10)
        .onChange(of: snapshot.processError) { _, _ in onLayoutNeeded?() }
    }
}

private struct MenuWarningsSection: View {
    let monitor: Monitor
    var onWarningsChange: (() -> Void)?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let criticalWarnings = monitor.panelSnapshot.warnings.filter { !$0.contains("进程权限受限") }
        Group {
            if !criticalWarnings.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(criticalWarnings.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.popoverCardFill(for: scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.orange.opacity(scheme == .dark ? 0.14 : 0.08))
                        )
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.5)
                )
            }
        }
        .onChange(of: criticalWarnings) { _, _ in onWarningsChange?() }
    }
}

private struct MenuRingTile: View {
    let resource: Resource
    let snapshot: Snapshot
    let action: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let level = resource.loadLevel(snapshot)
        let gradient = Theme.metricGradient(resource, level: level, scheme: scheme)
        let accent = gradient.start
        let tile = VStack(spacing: 7) {
            RingGauge(
                value: resource.fraction(snapshot),
                centerText: resource.ringCenterText(snapshot),
                gradient: gradient,
                diameter: 48,
                lineWidth: 5.2
            )
            VStack(spacing: 2) {
                Text(resource.rawValue)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(resource.compactSubtitle(snapshot))
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.popoverCardFill(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    hovered && action != nil ? accent.opacity(0.42) : Theme.cardStroke(for: scheme),
                    lineWidth: hovered && action != nil ? 1 : 0.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeOut(duration: 0.14), value: hovered)

        if let action {
            Button(action: action) { tile }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .help(resource == .disk ? "在主窗口查看存储空间分析" : "在主窗口按 \(resource.rawValue) 排序查看")
        } else {
            tile
        }
    }
}

private struct MenuProcessRow: View {
    let row: ProcessRow
    let mode: MenuTopMode
    let cycleSummary: EnergyCycleSummary?
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let metricValue: (ratio: Double, text: String, gradient: GradientPair, accent: Color?)? = {
            switch mode {
            case .cpu:
                guard let cpu = row.cpu else { return nil }
                let level = LoadLevel.forProcessCPU(cpu)
                return (
                    min(1, cpu / 100),
                    percent(cpu),
                    Theme.metricGradient(.cpu, level: level, scheme: scheme),
                    Theme.processCPUAccent(for: cpu, scheme: scheme)
                )
            case .energy1h:
                if let joules = row.energy1hJoules {
                    let level = LoadLevel.forProcessEnergy1h(joules)
                    return (
                        min(1, joules / 3_600.0),
                        EnergyFormat.wattHours(fromJoules: joules),
                        Theme.energyGradient(level: level, scheme: scheme),
                        Theme.processEnergy1hAccent(for: joules, scheme: scheme)
                    )
                }
                guard let watts = row.energyWatts else { return nil }
                let level = LoadLevel.forProcessEnergy(watts)
                return (
                    min(1, watts / 5.0),
                    EnergyFormat.processWatts(watts),
                    Theme.energyGradient(level: level, scheme: scheme),
                    Theme.processEnergyAccent(for: watts, scheme: scheme)
                )
            case .energyCycle:
                let activeSeconds = cycleSummary?.activeSeconds ?? 0
                if let joules = row.energyCycleJoules {
                    let scale = max(1.0, min(6.0, activeSeconds / 3_600.0))
                    let level = LoadLevel.forProcessEnergyCycle(joules, activeSeconds: activeSeconds)
                    return (
                        min(1, joules / (3_600.0 * scale)),
                        EnergyFormat.wattHours(fromJoules: joules),
                        Theme.energyGradient(level: level, scheme: scheme),
                        Theme.processEnergyCycleAccent(
                            for: joules, activeSeconds: activeSeconds, scheme: scheme)
                    )
                }
                if let joules = row.energy1hJoules {
                    let level = LoadLevel.forProcessEnergy1h(joules)
                    return (
                        min(1, joules / 3_600.0),
                        EnergyFormat.wattHours(fromJoules: joules),
                        Theme.energyGradient(level: level, scheme: scheme),
                        Theme.processEnergy1hAccent(for: joules, scheme: scheme)
                    )
                }
                guard let watts = row.energyWatts else { return nil }
                let level = LoadLevel.forProcessEnergy(watts)
                return (
                    min(1, watts / 5.0),
                    EnergyFormat.processWatts(watts),
                    Theme.energyGradient(level: level, scheme: scheme),
                    Theme.processEnergyAccent(for: watts, scheme: scheme)
                )
            }
        }()

        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = appIcon(row.id) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 18, height: 18)
                }
                Text(row.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let metric = metricValue {
                    Meter(value: metric.ratio, gradient: metric.gradient, height: 4)
                        .frame(width: 34)
                    Text(metric.text)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(metric.accent ?? .secondary)
                        .frame(width: 58, alignment: .center)
                        .padding(.vertical, 2.5)
                        .background {
                            if let pillAccent = metric.accent {
                                Capsule().fill(pillAccent.opacity(scheme == .dark ? 0.18 : 0.11))
                            }
                        }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 6)
                    .opacity(hovered ? 1 : 0)
            }
            .padding(.leading, 6)
            .padding(.trailing, 3)
            .frame(height: 27)
            .background(
                hovered ? Theme.hoverFill(for: scheme) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(rowHelpText)
    }

    private var rowHelpText: String {
        switch mode {
        case .cpu:
            return "定位到 \(row.name) · PID \(row.id.pid)"
        case .energy1h:
            let h1 = row.energy1hJoules.map(EnergyFormat.wattHours(fromJoules:)) ?? "—"
            let instant = row.energyWatts.map(EnergyFormat.processWatts) ?? "—"
            return "定位到 \(row.name) · PID \(row.id.pid) · 1h能耗 \(h1) · 实时 \(instant)"
        case .energyCycle:
            let cycle = row.energyCycleJoules.map(EnergyFormat.wattHours(fromJoules:)) ?? "—"
            let h1 = row.energy1hJoules.map(EnergyFormat.wattHours(fromJoules:)) ?? "—"
            let scope = cycleSummary.map { "（\($0.compactBadge)）" } ?? ""
            return "定位到 \(row.name) · PID \(row.id.pid) · 本轮能耗 \(cycle)\(scope) · 1h \(h1)"
        }
    }
}

private struct MenuDualCardTile<Content: View>: View {
    let accent: Color
    let helpText: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content()
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.popoverCardFill(for: scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            hovered ? accent.opacity(0.42) : Theme.cardStroke(for: scheme),
                            lineWidth: hovered ? 1 : 0.5
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .animation(.easeOut(duration: 0.14), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(helpText)
    }
}

private struct MenuNetworkCompactCard: View {
    let monitor: Monitor

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let status = monitor.panelStatus
        let upColor = Theme.uploadColor(for: scheme)
        let downColor = Theme.downloadColor(for: scheme)
        let netAccent = Theme.networkAccent(for: scheme)
        let active = status.speed.map { $0.upload + $0.download > 0 } == true

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                IconBadge(symbol: "arrow.up.arrow.down", accent: netAccent, size: 20, iconSize: 10)
                Text("实时网速")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if status.networkError == nil {
                    Circle()
                        .fill(active ? Theme.statusGood(for: scheme) : Color.secondary.opacity(0.45))
                        .frame(width: 5.5, height: 5.5)
                }
            }

            if status.networkError != nil {
                VStack(spacing: 5) {
                    speedRow(label: "上行", symbol: "arrow.up", color: .secondary, value: "不可用")
                    speedRow(label: "下行", symbol: "arrow.down", color: .secondary, value: "—")
                }
            } else {
                VStack(spacing: 5) {
                    speedRow(label: "上行", symbol: "arrow.up", color: upColor, value: status.upload)
                    speedRow(label: "下行", symbol: "arrow.down", color: downColor, value: status.download)
                }
            }
        }
    }

    private func speedRow(label: String, symbol: String, color: Color, value: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color.opacity(scheme == .dark ? 0.2 : 0.13))
                .frame(width: 18, height: 18)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(color)
                }
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct PopoverSectionModifier: ViewModifier {
    let padding: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.popoverCardFill(for: scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.cardStroke(for: scheme), lineWidth: 0.5)
            )
    }
}

extension View {
    fileprivate func popoverSectionStyle(padding: CGFloat = 11) -> some View {
        modifier(PopoverSectionModifier(padding: padding))
    }
}
