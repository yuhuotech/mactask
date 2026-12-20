import AppKit
import SwiftUI

struct StorageView: View {
    @Bindable var analyzer: StorageAnalyzer
    @Bindable var cleaner: StorageCleaner
    @Binding var selectedEntry: StorageEntry?
    let query: String
    let deleteContext: StorageDeleteGuard.ValidationContext?
    let onRequestDeleteEntry: (StorageEntry) -> Void
    let onCleanupFinished: (StorageDeleteOutcome) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var expandedCategories: Set<String> = [
        "trash", "user-caches", "installers", "xcode", "pkg-caches", "user-logs",
    ]
    @State private var showBatchCleanAlert = false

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
            if analyzer.mode == .categories {
                breadcrumbBar(accent: diskAccent)
                Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
            } else if analyzer.mode == .largeFiles {
                largeFileFilterBar(accent: diskAccent)
                Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
            }
            content(accent: diskAccent)
        }
        .alert(
            cleaner.selectedAllInTrash
                ? "清空废纸篓中的 \(cleaner.selectedCount) 项（\(cleaner.selectedBytes.storageSize)）？"
                : "清理已选的 \(cleaner.selectedCount) 项（\(cleaner.selectedBytes.storageSize)）？",
            isPresented: $showBatchCleanAlert
        ) {
            if !cleaner.selectedAllInTrash {
                Button("移入废纸篓（可恢复）") {
                    cleaner.cleanSelected(mode: .moveToTrash, onComplete: onCleanupFinished)
                }
            }
            Button(cleaner.selectedAllInTrash ? "立即清空废纸篓" : "直接彻底删除（立即释放）", role: .destructive) {
                cleaner.cleanSelected(mode: .deletePermanently, onComplete: onCleanupFinished)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(
                cleaner.selectedAllInTrash
                    ? "废纸篓内文件清空后将立即释放磁盘空间且无法恢复。"
                    : "「移入废纸篓」安全可撤销（已位于废纸篓内的项目将直接清空）；「直接彻底删除」会立即释放磁盘空间且无法恢复。"
            )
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
                cleaner.rescan()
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
            if analyzer.breadcrumbs.isEmpty {
                Image(systemName: "folder.badge.questionmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("双击分类逐层下钻，或选择任意目录深度排查隐藏大文件")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Button {
                    selectedEntry = nil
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
                        selectedEntry = nil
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
            }

            Spacer(minLength: 8)

            if analyzer.loadingSubfolder {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("正在统计子目录…").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button {
                    selectedEntry = nil
                    analyzer.analyzeDirectory(FileManager.default.homeDirectoryForCurrentUser)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "house.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("分析主目录 (~)")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Theme.wellFill(for: scheme), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("直接扫描 ~ 下全部可见与隐藏文件夹，定位未归类的大体积目录")

                Button {
                    pickDirectoryForAnalysis()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("选择目录…")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(accent.opacity(scheme == .dark ? 0.16 : 0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("任选本地文件夹或外置硬盘目录进行逐层体积分析")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func largeFileFilterBar(accent: Color) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(LargeFileSizeFilter.allCases, id: \.self) { sizeFilter in
                    let selected = analyzer.largeSizeFilter == sizeFilter
                    Button {
                        analyzer.largeSizeFilter = sizeFilter
                    } label: {
                        Text(sizeFilter.rawValue)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(selected ? accent : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                selected ? accent.opacity(scheme == .dark ? 0.2 : 0.12) : .clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Theme.wellFill(for: scheme), in: Capsule())

            HStack(spacing: 2) {
                ForEach(LargeFileTypeFilter.allCases, id: \.self) { typeFilter in
                    let selected = analyzer.largeTypeFilter == typeFilter
                    Button {
                        analyzer.largeTypeFilter = typeFilter
                    } label: {
                        Text(typeFilter.rawValue)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? accent : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                selected ? accent.opacity(scheme == .dark ? 0.2 : 0.12) : .clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Theme.wellFill(for: scheme), in: Capsule())

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func pickDirectoryForAnalysis() {
        let panel = NSOpenPanel()
        panel.title = "选择要分析空间的文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            selectedEntry = nil
            analyzer.analyzeDirectory(url)
        }
    }

    @ViewBuilder
    private func content(accent: Color) -> some View {
        switch analyzer.mode {
        case .categories:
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
                            let canDelete =
                                !isRoot
                                && entry.path.map { path in
                                    if let deleteContext {
                                        return StorageDeleteGuard.validateDeletion(
                                            path: path, context: deleteContext
                                        ).isAllowed
                                    }
                                    return StorageDeleteGuard.validateDeletion(
                                        path: path, runningAppPaths: []
                                    ).isAllowed
                                } == true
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
                                onReveal: entry.path != nil ? { analyzer.revealInFinder(entry) } : nil,
                                onDelete: canDelete ? { onRequestDeleteEntry(entry) } : nil
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }

        case .largeFiles:
            let items = analyzer.filteredLargeFiles(query: query)
            let maxBytes = max(1, items.first?.size ?? 1)
            if items.isEmpty {
                emptyState(
                    scanning: analyzer.scanning,
                    emptyTitle: query.isEmpty ? "当前筛选下未发现大文件或应用" : "没有匹配的大文件",
                    symbol: query.isEmpty ? "checkmark.circle" : "magnifyingglass"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { entry in
                            let canDelete =
                                entry.path.map { path in
                                    if let deleteContext {
                                        return StorageDeleteGuard.validateDeletion(
                                            path: path, context: deleteContext
                                        ).isAllowed
                                    }
                                    return StorageDeleteGuard.validateDeletion(
                                        path: path, runningAppPaths: []
                                    ).isAllowed
                                } == true
                            LargeFileRow(
                                entry: entry,
                                selected: selectedEntry?.id == entry.id,
                                barFraction: Double(entry.size) / Double(maxBytes),
                                onSelect: {
                                    selectedEntry = selectedEntry?.id == entry.id ? nil : entry
                                },
                                onReveal: { analyzer.revealInFinder(entry) },
                                onDelete: canDelete ? { onRequestDeleteEntry(entry) } : nil
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }

        case .cleanup:
            cleanupContent(accent: accent)
        }
    }

    private func cleanupContent(accent: Color) -> some View {
        let filteredCategories = filteredCleanupCategories
        return VStack(spacing: 0) {
            cleanupActionBar(accent: accent)
            Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)

            if cleaner.scanning && cleaner.categories.isEmpty {
                VStack(spacing: 8) {
                    ProgressView("正在扫描可清理的缓存、日志、安装包与开发数据…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredCategories.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "非常干净，暂无可清理项" : "没有匹配的清理项",
                    systemImage: query.isEmpty ? "sparkles" : "magnifyingglass"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let outcome = cleaner.lastOutcome {
                            cleanupOutcomeBanner(outcome)
                        }
                        let isFiltered = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ForEach(filteredCategories) { category in
                            let visibleIDs = isFiltered ? Set(category.items.map(\.id)) : nil
                            CleanupCategoryCard(
                                category: category,
                                expanded: expandedCategories.contains(category.id),
                                cleaning: cleaner.cleaning,
                                onToggleExpand: {
                                    if expandedCategories.contains(category.id) {
                                        expandedCategories.remove(category.id)
                                    } else {
                                        expandedCategories.insert(category.id)
                                    }
                                },
                                onToggleCategory: { selected in
                                    cleaner.toggleCategory(
                                        id: category.id, selected: selected, onlyItemIDs: visibleIDs)
                                },
                                onToggleItem: { itemID in
                                    cleaner.toggleItem(categoryID: category.id, itemID: itemID)
                                },
                                onRevealItem: { path in
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                },
                                onAuthorize: {
                                    analyzer.openFullDiskAccessSettings()
                                }
                            )
                        }
                        snapshotInfoFooter
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    private var filteredCleanupCategories: [CleanupCategory] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return cleaner.categories }
        return cleaner.categories.compactMap { cat in
            if cat.name.localizedCaseInsensitiveContains(term)
                || cat.subtitle.localizedCaseInsensitiveContains(term)
            {
                return cat
            }
            let matchingItems = cat.items.filter {
                $0.name.localizedCaseInsensitiveContains(term) || $0.path.localizedCaseInsensitiveContains(term)
            }
            guard !matchingItems.isEmpty else { return nil }
            var copy = cat
            copy.items = matchingItems
            return copy
        }
    }

    private func cleanupActionBar(accent: Color) -> some View {
        HStack(spacing: 12) {
            IconBadge(symbol: "sparkles", accent: accent, size: 30, iconSize: 13.5)
            VStack(alignment: .leading, spacing: 2) {
                if cleaner.cleaning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在清理 \(Int((cleaner.cleanProgress * 100).rounded()))%")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        if let current = cleaner.cleaningItemName {
                            Text("· \(current)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(
                            cleaner.selectedCount > 0
                                ? "已选 \(cleaner.selectedCount) 项 · 预计释放 \(cleaner.selectedBytes.storageSize)"
                                : "共发现 \(cleaner.totalReclaimableBytes.storageSize) 可清理空间"
                        )
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    }
                    HStack(spacing: 10) {
                        Text("按安全等级分类，清理时可自选移入废纸篓或直接彻底删除")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Button("全选推荐") { cleaner.selectSafeRecommended() }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(accent)
                            .buttonStyle(.plain)
                        Button("取消全选") { cleaner.deselectAll() }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            Button {
                showBatchCleanAlert = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(
                        cleaner.selectedCount > 0
                            ? "清理所选 (\(cleaner.selectedBytes.compactDiskSize))"
                            : "清理所选"
                    )
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6.5)
                .background(
                    (cleaner.selectedCount > 0 && !cleaner.cleaning ? accent : Color.secondary.opacity(0.45))
                        .gradient,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(cleaner.selectedCount == 0 || cleaner.cleaning)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(accent.opacity(scheme == .dark ? 0.08 : 0.045))
    }

    private func cleanupOutcomeBanner(_ outcome: StorageDeleteOutcome) -> some View {
        let good = outcome.deletedCount > 0 && outcome.skipped.isEmpty
        let tint: Color = good ? Theme.statusGood(for: scheme) : .orange
        return HStack(spacing: 8) {
            Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(tint)
            Text(outcome.summaryText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button {
                cleaner.dismissOutcome()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(scheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(tint.opacity(0.28), lineWidth: 0.6))
    }

    @ViewBuilder
    private var snapshotInfoFooter: some View {
        let purgeable = analyzer.breakdown?.purgeable ?? 0
        let snapCount = cleaner.localSnapshots?.count ?? 0
        if purgeable > 0 || snapCount > 0 {
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(
                    "系统另含 \(purgeable.compactDiskSize) APFS 可清除空间"
                        + (snapCount > 0 ? "（检测到 \(snapCount) 个本地时间机器快照）" : "")
                        + "，由 macOS 在磁盘紧张时自动回收。"
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 9))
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

private struct CleanupCategoryCard: View {
    let category: CleanupCategory
    let expanded: Bool
    let cleaning: Bool
    let onToggleExpand: () -> Void
    let onToggleCategory: (Bool) -> Void
    let onToggleItem: (String) -> Void
    let onRevealItem: (String) -> Void
    let onAuthorize: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = Color(hex: category.accentHex)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    onToggleCategory(!category.allSelected)
                } label: {
                    Image(
                        systemName: category.allSelected
                            ? "checkmark.square.fill"
                            : (category.partiallySelected ? "minus.square.fill" : "square")
                    )
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(
                        category.items.isEmpty || category.accessDenied
                            ? Color.secondary.opacity(0.35)
                            : (category.selectedCount > 0 ? accent : .secondary)
                    )
                }
                .buttonStyle(.plain)
                .disabled(category.items.isEmpty || category.accessDenied || cleaning)

                IconBadge(symbol: category.symbol, accent: accent, size: 28, iconSize: 12.5)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(category.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        MetricPillBadge(text: category.safety.rawValue, accent: safetyColor(category.safety))
                        if category.accessDenied {
                            MetricPillBadge(text: "需磁盘权限", accent: .orange)
                        } else if !category.items.isEmpty {
                            Text("\(category.selectedCount)/\(category.items.count) 项")
                                .font(.system(size: 10.5, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text(category.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if category.accessDenied {
                    Button("前往授权", action: onAuthorize)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
                        .buttonStyle(.plain)
                } else {
                    Text(category.totalSize > 0 ? category.totalSize.storageSize : "已清空")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(category.totalSize > 0 ? .primary : .tertiary)

                    if !category.items.isEmpty {
                        Button(action: onToggleExpand) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture {
                if !category.items.isEmpty && !category.accessDenied {
                    onToggleExpand()
                }
            }

            if expanded && !category.items.isEmpty && !category.accessDenied {
                Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.5)
                LazyVStack(spacing: 0) {
                    ForEach(category.items) { item in
                        CleanupItemRow(
                            item: item,
                            accent: accent,
                            disabled: cleaning,
                            onToggle: { onToggleItem(item.id) },
                            onReveal: { onRevealItem(item.path) }
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.6)
        )
    }

    private func safetyColor(_ safety: CleanupSafetyLevel) -> Color {
        switch safety {
        case .safe: Theme.statusGood(for: scheme)
        case .developer: Theme.metricAccent(.memory, scheme: scheme)
        case .caution: .orange
        }
    }
}

private struct CleanupItemRow: View {
    let item: CleanupItem
    let accent: Color
    let disabled: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: item.selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(item.selected ? accent : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(disabled)

            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if item.safety == .caution {
                        Text("按需")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
                    }
                }
                Text(item.shortPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Text(item.size.storageSize)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)

            Button(action: onReveal) {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 11.5))
                    .foregroundStyle(hovered ? accent : .secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovered ? 1 : 0.45)
            .help("在访达中查看：\(item.note)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5.5)
        .background(hovered ? Theme.hoverFill(for: scheme) : .clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if !disabled { onToggle() }
        }
        .onHover { hovered = $0 }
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
    let onDelete: (() -> Void)?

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
                if let onDelete {
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(hovered ? Color.red : .secondary)
                    }
                    .buttonStyle(.plain)
                    .opacity(hovered || selected ? 0.95 : 0)
                    .help("移入废纸篓或直接彻底删除")
                }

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
    let onDelete: (() -> Void)?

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

            HStack(spacing: 6) {
                if let onDelete {
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(hovered ? Color.red : .secondary)
                    }
                    .buttonStyle(.plain)
                    .opacity(hovered || selected ? 0.95 : 0)
                    .help("移入废纸篓或直接彻底删除")
                }

                Button(action: onReveal) {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(hovered || selected ? accent : .secondary)
                }
                .buttonStyle(.plain)
                .opacity(hovered || selected ? 1 : 0.5)
                .help("在访达中显示")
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
