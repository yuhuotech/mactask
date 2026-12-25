import AppKit
import SwiftUI

struct NetworkView: View {
    @Bindable var networkMonitor: ProcessNetworkMonitor
    @Binding var selectedPID: Int32?
    let physicalTotalRate: Double?
    let query: String
    let onLocatePID: (Int32) -> Void
    var onOpenApp: ((ProcessNetworkRow) -> Void)? = nil
    var onRevealInFinder: ((ProcessNetworkRow) -> Void)? = nil
    var onCopyPath: ((ProcessNetworkRow) -> Void)? = nil
    var onCopyPID: ((Int32) -> Void)? = nil
    var onAddToWatchdog: ((ProcessNetworkRow) -> Void)? = nil
    var onRequestTerminate: ((ProcessNetworkRow) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let rows = networkMonitor.filtered(query: query)
        let netAccent = Theme.networkAccent(for: scheme)
        let maxRate = max(1024, rows.map(\.totalRate).max() ?? 1024)

        VStack(spacing: 0) {
            columnHeader(accent: netAccent)
            Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
            content(rows: rows, maxRate: maxRate)
        }
    }

    private func columnHeader(accent: Color) -> some View {
        HStack(spacing: 10) {
            headerButton(.name, alignment: .leading, accent: accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            headerButton(.download, alignment: .trailing, accent: accent)
                .frame(width: 92, alignment: .trailing)
            headerButton(.upload, alignment: .trailing, accent: accent)
                .frame(width: 92, alignment: .trailing)
            headerButton(.total, alignment: .trailing, accent: accent)
                .frame(width: 124, alignment: .trailing)
            headerButton(.session, alignment: .trailing, accent: accent)
                .frame(width: 120, alignment: .trailing)
            headerButton(.pid, alignment: .trailing, accent: accent)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func headerButton(_ column: NetworkColumn, alignment: Alignment, accent: Color) -> some View {
        let selected = networkMonitor.order.column == column
        return Button {
            networkMonitor.order.toggle(column)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing && selected {
                    Image(systemName: networkMonitor.order.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(accent)
                }
                Text(column.rawValue)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                if alignment == .leading && selected {
                    Image(systemName: networkMonitor.order.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(accent)
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func content(rows: [ProcessNetworkRow], maxRate: Double) -> some View {
        if let error = networkMonitor.error {
            VStack(spacing: 10) {
                ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                Button("重新连接") {
                    networkMonitor.restart()
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            VStack {
                if networkMonitor.running && networkMonitor.updatedAt == nil {
                    ProgressView("正在采集应用流量…")
                } else {
                    ContentUnavailableView(
                        query.isEmpty ? "当前暂无活跃联网应用" : "没有匹配的联网应用",
                        systemImage: query.isEmpty ? "network" : "magnifyingglass"
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { row in
                        NetworkProcessRowView(
                            row: row,
                            selected: selectedPID == row.pid,
                            maxRate: maxRate,
                            virtualTraffic: row.isLikelyVirtualTraffic(physicalTotalRate: physicalTotalRate),
                            onSelect: {
                                selectedPID = selectedPID == row.pid ? nil : row.pid
                            },
                            onLocate: { onLocatePID(row.pid) },
                            onOpenApp: onOpenApp.map { handler in { handler(row) } },
                            onRevealInFinder: onRevealInFinder.map { handler in { handler(row) } },
                            onCopyPath: onCopyPath.map { handler in { handler(row) } },
                            onCopyPID: onCopyPID.map { handler in { handler(row.pid) } },
                            onAddToWatchdog: onAddToWatchdog.map { handler in { handler(row) } },
                            onRequestTerminate: onRequestTerminate.map { handler in { handler(row) } }
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
    }
}

private struct NetworkProcessRowView: View {
    let row: ProcessNetworkRow
    let selected: Bool
    let maxRate: Double
    let virtualTraffic: Bool
    let onSelect: () -> Void
    let onLocate: () -> Void
    let onOpenApp: (() -> Void)?
    let onRevealInFinder: (() -> Void)?
    let onCopyPath: (() -> Void)?
    let onCopyPID: (() -> Void)?
    let onAddToWatchdog: (() -> Void)?
    let onRequestTerminate: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let downColor = Theme.downloadColor(for: scheme)
        let upColor = Theme.uploadColor(for: scheme)
        let netAccent = Theme.networkAccent(for: scheme)
        let activeDownload = row.downloadRate >= 1024
        let activeUpload = row.uploadRate >= 1024
        let barRatio = row.totalRate > 0 ? min(1, row.totalRate / maxRate) : 0

        HStack(spacing: 10) {
            HStack(spacing: 8) {
                if let icon = appIcon(pid: row.pid, processID: row.processID) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                }
                Text(row.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if virtualTraffic {
                    MetricPillBadge(text: "虚拟隧道", accent: .orange)
                        .help("速率远超物理网卡总网速，包含 TUN/VPN 虚拟网卡内部流量或环路")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            rateCell(value: row.downloadRate, active: activeDownload, color: downColor)
                .frame(width: 92, alignment: .trailing)

            rateCell(value: row.uploadRate, active: activeUpload, color: upColor)
                .frame(width: 92, alignment: .trailing)

            HStack(spacing: 6) {
                FixedCapsuleBar(
                    fraction: barRatio,
                    gradient: GradientPair(
                        start: virtualTraffic ? .orange : netAccent,
                        end: virtualTraffic ? .orange.opacity(0.75) : downColor
                    ),
                    width: 40,
                    height: 4.5
                )
                Text(NetworkSpeed.format(row.totalRate))
                    .font(
                        .system(size: 12, weight: row.totalRate >= 1024 ? .semibold : .regular, design: .rounded)
                    )
                    .monospacedDigit()
                    .foregroundStyle(row.totalRate >= 1024 ? .primary : .secondary)
                    .frame(width: 72, alignment: .trailing)
            }
            .frame(width: 124, alignment: .trailing)

            Text("↓\(formattedTrafficBytes(row.sessionDownload)) · ↑\(formattedTrafficBytes(row.sessionUpload))")
                .font(.system(size: 11, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 120, alignment: .trailing)

            Text("\(row.pid)")
                .font(.system(size: 11.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(netAccent.opacity(scheme == .dark ? 0.18 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(netAccent.opacity(0.32), lineWidth: 0.75)
                    )
            } else if hovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.hoverFill(for: scheme))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2, perform: onLocate)
        .onTapGesture(perform: onSelect)
        .contextMenu {
            if let onOpenApp {
                Button {
                    onOpenApp()
                } label: {
                    Label("打开应用", systemImage: "arrow.up.forward.app")
                }
            }
            Button {
                onLocate()
            } label: {
                Label("定位到进程列表", systemImage: "scope")
            }
            if let onRevealInFinder {
                Button {
                    onRevealInFinder()
                } label: {
                    Label("在访达中显示", systemImage: "arrow.up.forward.square")
                }
            }
            Divider()
            if let onCopyPath {
                Button {
                    onCopyPath()
                } label: {
                    Label("复制路径", systemImage: "doc.on.doc")
                }
            }
            if let onCopyPID {
                Button {
                    onCopyPID()
                } label: {
                    Label("复制 PID（\(row.pid)）", systemImage: "number")
                }
            }
            if onAddToWatchdog != nil || onRequestTerminate != nil {
                Divider()
            }
            if let onAddToWatchdog {
                Button {
                    onAddToWatchdog()
                } label: {
                    Label("加入 CPU 守护…", systemImage: "shield.lefthalf.filled")
                }
            }
            if let onRequestTerminate {
                Button(role: .destructive) {
                    onRequestTerminate()
                } label: {
                    Label("结束进程…", systemImage: "xmark.octagon")
                }
            }
        }
        .onHover { hovered = $0 }
        .help("单击查看进程详情，双击在进程列表中定位 \(row.name) · PID \(row.pid)")
    }

    private func rateCell(value: Double, active: Bool, color: Color) -> some View {
        Text(NetworkSpeed.format(value))
            .font(.system(size: 12, weight: active ? .semibold : .regular, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(
                active ? AnyShapeStyle(color) : (value > 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            )
            .padding(.horizontal, active ? 7 : 0)
            .padding(.vertical, active ? 2.5 : 0)
            .background {
                if active {
                    Capsule().fill(color.opacity(scheme == .dark ? 0.18 : 0.12))
                }
            }
    }
}
