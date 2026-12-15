import AppKit
import SwiftUI

struct StorageView: View {
    @Bindable var analyzer: StorageAnalyzer
    @Binding var selectedEntry: StorageEntry?
    let query: String

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let diskAccent = Theme.metricAccent(.disk, scheme: scheme)
        VStack(spacing: 0) {
            if let breakdown = analyzer.breakdown {
                breakdownBar(breakdown)
                Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
            }
            if !analyzer.hasFullDiskAccess {
                permissionBanner(accent: diskAccent)
                Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
            }
            if analyzer.mode == .categories && !analyzer.breadcrumbs.isEmpty {
                breadcrumbBar(accent: diskAccent)
                Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
            }
            content(accent: diskAccent)
        }
    }

    private func breakdownBar(_ breakdown: DiskBreakdown) -> some View {
        let total = max(1, Double(breakdown.total))
        let usedRatio = min(1, Double(breakdown.actualUsed) / total)
        let purgeableRatio = min(max(0, 1 - usedRatio), Double(breakdown.purgeable) / total)
        let usedGradient = Theme.metricGradient(
            .disk, level: LoadLevel.forRatio(usedRatio, resource: .disk), scheme: scheme
        )
        let purgeableColor = scheme == .dark ? Color(hex: 0x38BDF8) : Color(hex: 0x0EA5E9)

        return VStack(alignment: .leading, spacing: 7) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.trackFill(for: scheme))
                    HStack(spacing: 1.5) {
                        if usedRatio > 0 {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(usedGradient.linear)
                                .frame(width: max(4, width * usedRatio))
                        }
                        if purgeableRatio > 0.004 {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(purgeableColor.opacity(scheme == .dark ? 0.65 : 0.5))
                                .frame(width: max(4, width * purgeableRatio))
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 7)

            HStack(spacing: 16) {
                legendDot(color: usedGradient.start, title: "实际占用", value: breakdown.actualUsed.compactDiskSize)
                if breakdown.purgeable > 0 {
                    legendDot(color: purgeableColor, title: "可清理缓存", value: breakdown.purgeable.compactDiskSize)
                }
                legendDot(
                    color: Theme.trackFill(for: scheme), title: "严格可用", value: breakdown.strictFree.compactDiskSize
                )
                Spacer()
                Text("总容量 \(breakdown.total.compactDiskSize)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func legendDot(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    private func permissionBanner(accent: Color) -> some View {
        HStack(spacing: 12) {
            IconBadge(symbol: "lock.shield.fill", accent: accent, size: 28, iconSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text("开启「完全磁盘访问权限」，一次性统计全部目录（不再反复弹窗）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("当前已跳过受保护目录（下载、桌面、文稿、应用数据与缓存），在系统设置中勾选本应用并重开即可。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("前往授权") {
                analyzer.openFullDiskAccessSettings()
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .background(accent.gradient, in: Capsule())
            .buttonStyle(.plain)

            Button("刷新状态") {
                analyzer.rescan()
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(Theme.wellFill(for: scheme), in: Capsule())
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(accent.opacity(scheme == .dark ? 0.10 : 0.055))
    }

    private func breadcrumbBar(accent: Color) -> some View {
        HStack(spacing: 6) {
            Button {
                analyzer.popToRoot()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("全部分类")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(accent.opacity(scheme == .dark ? 0.16 : 0.10), in: Capsule())
            }
            .buttonStyle(.plain)

            ForEach(analyzer.breadcrumbs) { crumb in
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                let isLast = crumb.id == analyzer.breadcrumbs.last?.id
                Button {
                    analyzer.popToBreadcrumb(id: crumb.id)
                } label: {
                    Text(crumb.title)
                        .font(.system(size: 11.5, weight: isLast ? .semibold : .medium))
                        .foregroundStyle(isLast ? .primary : .secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(isLast)
            }

            Spacer()

            if analyzer.loadingSubfolder {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("正在统计子目录…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func content(accent: Color) -> some View {
        if analyzer.mode == .categories {
            let items = analyzer.currentItems.filter { $0.matches(query) }
            let totalBytes = max(1, items.reduce(UInt64(0)) { $0 &+ $1.size })
            let maxBytes = max(1, items.first?.size ?? 1)
            let isRoot = analyzer.breadcrumbs.isEmpty

            if items.isEmpty {
                emptyState(
                    scanning: analyzer.scanning || analyzer.loadingSubfolder,
                    emptyTitle: query.isEmpty ? "当前目录为空" : "没有匹配的目录或文件",
                    symbol: query.isEmpty ? "folder" : "magnifyingglass"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { entry in
                            StorageEntryRow(
                                entry: entry,
                                isTopCategory: isRoot,
                                selected: selectedEntry?.id == entry.id,
                                shareFraction: Double(entry.size) / Double(totalBytes),
                                barFraction: Double(entry.size) / Double(maxBytes),
                                onSelect: {
                                    selectedEntry = selectedEntry?.id == entry.id ? nil : entry
                                },
                                onDrillDown: entry.canDrillDown
                                    ? {
                                        selectedEntry = nil
                                        analyzer.drillInto(entry)
                                    } : nil,
                                onReveal: entry.path != nil ? { analyzer.revealInFinder(entry) } : nil
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        } else {
            let items = analyzer.largeFiles.filter { $0.matches(query) }
            let maxBytes = max(1, items.first?.size ?? 1)
            if items.isEmpty {
                emptyState(
                    scanning: analyzer.scanning,
                    emptyTitle: query.isEmpty ? "未发现大于 50 MB 的文件或应用" : "没有匹配的大文件",
                    symbol: query.isEmpty ? "checkmark.circle" : "magnifyingglass"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { entry in
                            LargeFileRow(
                                entry: entry,
                                selected: selectedEntry?.id == entry.id,
                                barFraction: Double(entry.size) / Double(maxBytes),
                                onSelect: {
                                    selectedEntry = selectedEntry?.id == entry.id ? nil : entry
                                },
                                onReveal: { analyzer.revealInFinder(entry) }
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    @ViewBuilder
    private func emptyState(scanning: Bool, emptyTitle: String, symbol: String) -> some View {
        VStack {
            if scanning {
                ProgressView("正在分析存储空间…")
                    .controlSize(.regular)
            } else {
                ContentUnavailableView(emptyTitle, systemImage: symbol)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StorageEntryRow: View {
    let entry: StorageEntry
    let isTopCategory: Bool
    let selected: Bool
    let shareFraction: Double
    let barFraction: Double
    let onSelect: () -> Void
    let onDrillDown: (() -> Void)?
    let onReveal: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let accent = Color(hex: entry.accentHex)
        let gradient = GradientPair(start: accent, end: accent.opacity(0.72))

        HStack(spacing: 10) {
            rowIcon(accent: accent)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if entry.accessDenied {
                        MetricPillBadge(text: "点击授权", accent: .orange)
                    } else if entry.isPackage {
                        Text("应用/包")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.wellFill(for: scheme), in: Capsule())
                    }
                }
                Text(entry.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if !entry.accessDenied {
                FixedCapsuleBar(fraction: barFraction, gradient: gradient, width: 100, height: 5.5)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(entry.size.storageSize)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(String(format: "%.1f%%", shareFraction * 100))
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .frame(width: 78, alignment: .trailing)
            }

            HStack(spacing: 6) {
                if let onReveal {
                    Button(action: onReveal) {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(hovered ? accent : .secondary)
                    }
                    .buttonStyle(.plain)
                    .opacity(hovered || selected ? 1 : 0.45)
                    .help("在访达中显示")
                } else {
                    Color.clear.frame(width: 14, height: 14)
                }

                if let onDrillDown {
                    Button(action: onDrillDown) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(hovered || selected ? accent : .secondary)
                            .frame(width: 16, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("进入目录查看子项（也可双击行）")
                } else {
                    Color.clear.frame(width: 16, height: 20)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent.opacity(scheme == .dark ? 0.18 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(accent.opacity(0.32), lineWidth: 0.75)
                    )
            } else if hovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.hoverFill(for: scheme))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2) {
            if let onDrillDown {
                onDrillDown()
            } else if let onReveal {
                onReveal()
            }
        }
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private func rowIcon(accent: Color) -> some View {
        if isTopCategory {
            IconBadge(symbol: entry.symbol, accent: accent, size: 28, iconSize: 12.5)
        } else if let path = entry.path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
        } else {
            IconBadge(symbol: entry.symbol, accent: accent, size: 24, iconSize: 11)
        }
    }
}

private struct LargeFileRow: View {
    let entry: StorageEntry
    let selected: Bool
    let barFraction: Double
    let onSelect: () -> Void
    let onReveal: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let accent = Color(hex: entry.accentHex)
        let gradient = GradientPair(start: accent, end: accent.opacity(0.72))

        HStack(spacing: 10) {
            if let path = entry.path {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
            } else {
                IconBadge(symbol: entry.symbol, accent: accent, size: 24, iconSize: 11)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    MetricPillBadge(text: entry.categoryName, accent: accent)
                }
                Text(entry.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if let date = entry.modifiedAt {
                Text(date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)))
                    .font(.system(size: 11, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .frame(width: 78, alignment: .trailing)
            }

            FixedCapsuleBar(fraction: barFraction, gradient: gradient, width: 84, height: 5.5)

            Text(entry.size.storageSize)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .frame(width: 76, alignment: .trailing)

            Button(action: onReveal) {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(hovered || selected ? accent : .secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovered || selected ? 1 : 0.5)
            .help("在访达中显示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent.opacity(scheme == .dark ? 0.18 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(accent.opacity(0.32), lineWidth: 0.75)
                    )
            } else if hovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.hoverFill(for: scheme))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2, perform: onReveal)
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
    }
}

struct FixedCapsuleBar: View {
    let fraction: Double
    let gradient: GradientPair
    let width: CGFloat
    let height: CGFloat

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let clamped = min(1, max(0, fraction))
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Theme.trackFill(for: scheme))
                .frame(width: width, height: height)
            if clamped > 0 {
                Capsule()
                    .fill(gradient.linear)
                    .frame(width: max(height, width * clamped), height: height)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

extension UInt64 {
    var storageSize: String {
        formatted(.byteCount(style: .file))
    }
}
