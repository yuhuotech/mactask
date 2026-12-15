import AppKit
import SwiftUI

struct MenuPanel: View {
    let monitor: Monitor
    let updater: Updater
    let onOpenMain: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hoverCheckUpdate = false
    @State private var hoverOpenMain = false
    @State private var hoverQuit = false

    var body: some View {
        let snapshot = monitor.snapshot
        let chromeFill =
            scheme == .dark ? Color(hex: 0x20242D, opacity: 0.86) : Color(hex: 0xFFFFFF, opacity: 0.78)
        let bodyFill =
            scheme == .dark ? Color(hex: 0x13161C, opacity: 0.86) : Color(hex: 0xEBEEF4, opacity: 0.88)

        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(chromeFill)

            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(height: 0.75)

            VStack(alignment: .leading, spacing: 9) {
                heroResources(snapshot: snapshot)
                Button {
                    monitor.selectSection(.network)
                    onOpenMain()
                } label: {
                    NetworkRates(monitor: monitor, compact: true)
                        .popoverSectionStyle()
                }
                .buttonStyle(.plain)
                .help("在主窗口查看应用实时网速排行")
                topProcesses(snapshot: snapshot)
                let criticalWarnings = snapshot.warnings.filter { !$0.contains("进程权限受限") }
                if !criticalWarnings.isEmpty {
                    noticeStrip(
                        text: criticalWarnings.joined(separator: " · "), symbol: "exclamationmark.triangle.fill")
                }
                UpdateBanner(updater: updater)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(bodyFill)

            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(height: 0.75)

            footer
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(chromeFill)
        }
        .frame(width: 356)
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
                    hoverCheckUpdate ? Theme.hoverFill(for: scheme) : Theme.wellFill(for: scheme),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .disabled(updater.state.isBusy)
            .onHover { hoverCheckUpdate = $0 }
        }
    }

    private func heroResources(snapshot: Snapshot) -> some View {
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

    private func topProcesses(snapshot: Snapshot) -> some View {
        let accent = Theme.metricAccent(.cpu, scheme: scheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                IconBadge(symbol: "flame.fill", accent: accent, size: 20, iconSize: 10)
                Text("CPU 占用最高")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("点击定位")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
            }

            VStack(spacing: 2) {
                if let error = snapshot.processError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 132, alignment: .center)
                } else if snapshot.top.isEmpty {
                    HStack(spacing: 6) {
                        if snapshot.cpu == nil {
                            ProgressView().controlSize(.small)
                        }
                        Text(snapshot.cpu == nil ? "正在采集进程…" : "暂无可读进程")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 132, alignment: .center)
                } else {
                    ForEach(snapshot.top) { row in
                        MenuProcessRow(row: row) {
                            monitor.locate(row)
                            onOpenMain()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        }
        .popoverSectionStyle(padding: 10)
    }

    private func noticeStrip(text: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(text)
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
                .padding(.vertical, 7)
                .background(
                    primaryAccent.opacity(
                        hoverOpenMain
                            ? (scheme == .dark ? 0.26 : 0.18)
                            : (scheme == .dark ? 0.18 : 0.11)
                    ),
                    in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(primaryAccent.opacity(hoverOpenMain ? 0.44 : 0.26), lineWidth: 0.6)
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
                .padding(.vertical, 7)
                .background(
                    hoverQuit ? Color.red.opacity(scheme == .dark ? 0.20 : 0.10) : Theme.wellFill(for: scheme),
                    in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(
                            hoverQuit ? Color.red.opacity(0.36) : Theme.subtleSeparator(for: scheme),
                            lineWidth: 0.6
                        )
                )
            }
            .buttonStyle(.plain)
            .onHover { hoverQuit = $0 }
        }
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
                .shadow(color: Theme.cardShadow(for: scheme), radius: 2.5, x: 0, y: 1)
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
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let cpu = row.cpu
        let level = LoadLevel.forProcessCPU(cpu)
        let barGradient = Theme.metricGradient(.cpu, level: level, scheme: scheme)
        let pillAccent = Theme.processCPUAccent(for: cpu, scheme: scheme)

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
                if let cpu {
                    Meter(value: min(1, cpu / 100), gradient: barGradient, height: 4)
                        .frame(width: 34)
                    Text(percent(cpu))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(pillAccent ?? .secondary)
                        .frame(width: 52, alignment: .center)
                        .padding(.vertical, 2.5)
                        .background {
                            if let pillAccent {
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
        .help("定位到 \(row.name) · PID \(row.id.pid)")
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
                    .shadow(color: Theme.cardShadow(for: scheme), radius: 2.5, x: 0, y: 1)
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
