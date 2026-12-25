import AppKit
import SwiftUI

private struct SidebarGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct WatchdogEditorContext: Identifiable {
    let id = UUID()
    let rule: CPUWatchdogRule
    let isEditing: Bool
}

struct Dashboard: View {
    @Bindable var monitor: Monitor
    let updater: Updater
    @Bindable var watchdog: CPUWatchdogController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    @State private var searching = false
    @State private var storage = StorageAnalyzer()
    @State private var storageCleaner = StorageCleaner()
    @State private var networkMonitor: ProcessNetworkMonitor?
    @State private var memoryReclaimer = MemoryReclaimer()
    @State private var hoverRescan = false
    @State private var selectedStorageEntry: StorageEntry?
    @State private var pendingStorageDelete: StorageEntry?
    @State private var pendingProcessTermination: ProcessTerminationTarget?
    @State private var selectedNetworkPID: Int32?
    @State private var inspectedProcess: ProcessDetail?
    @State private var inspectedStorage: StorageDetail?
    @State private var watchdogEditor: WatchdogEditorContext?

    var body: some View {
        let snapshot = monitor.mainSnapshot
        let rows =
            monitor.section.isProcessList
            ? snapshot.filtered(query: monitor.query, order: monitor.order)
            : []
        let accent = Theme.metricAccent(.cpu, scheme: scheme)

        let base = mainContent(snapshot: snapshot, rows: rows, accent: accent)
        let observed = attachLifecycleObservers(to: base)
        return attachModals(to: observed)
    }

    private func mainContent(snapshot: Snapshot, rows: [ProcessRow], accent: Color) -> some View {
        HStack(spacing: 0) {
            sidebar(snapshot: snapshot)
                .frame(width: 194)
                .background {
                    SidebarGlassBackground()
                        .overlay(Theme.windowCanvas(for: scheme).opacity(scheme == .dark ? 0.52 : 0.45))
                }
            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(width: 1)
            detailPane(snapshot: snapshot, rows: rows, accent: accent)
        }
        .frame(minWidth: 820, minHeight: 500)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                searchField(accent: accent)
            }
        }
        .background {
            Button("收起详情") { clearCurrentSelection() }
                .keyboardShortcut(.escape, modifiers: []).opacity(0).accessibilityHidden(true)
        }
    }

    private func attachLifecycleObservers<Content: View>(to content: Content) -> some View {
        content
            .onAppear {
                monitor.openMainWindow = { openWindow(id: "main") }
                ensureNetworkMonitor()
                syncSectionWorkers()
                refreshInspector()
            }
            .onDisappear {
                networkMonitor?.stop()
                storage.cancelScan()
                storageCleaner.cancel()
                memoryReclaimer.cancel()
                monitor.setMemoryReclaimActive(false)
            }
            .onChange(of: monitor.section) { _, next in
                if next != .storage { selectedStorageEntry = nil }
                if next != .network { selectedNetworkPID = nil }
                syncSectionWorkers()
                refreshInspector()
            }
            .onChange(of: monitor.mainVisible) { _, _ in
                syncSectionWorkers()
            }
            .onChange(of: monitor.selection) { _, _ in
                refreshInspector()
            }
            .onChange(of: selectedNetworkPID) { _, _ in
                refreshInspector()
            }
            .onChange(of: selectedStorageEntry) { _, _ in
                refreshInspector()
            }
            .onChange(of: storage.mode) { _, _ in
                selectedStorageEntry = nil
            }
            .onChange(of: storage.breadcrumbs) { _, _ in
                selectedStorageEntry = nil
            }
            .onChange(of: monitor.mainSnapshot.timestamp) { _, _ in
                if monitor.section.supportsProcessSelection && monitor.selection != nil {
                    refreshInspector()
                } else if monitor.section == .network && selectedNetworkPID != nil {
                    refreshInspector()
                }
            }
    }

    private func attachModals<Content: View>(to content: Content) -> some View {
        let storageAlertPresented = Binding(
            get: { pendingStorageDelete != nil },
            set: { if !$0 { pendingStorageDelete = nil } }
        )
        let terminationAlertPresented = Binding(
            get: { pendingProcessTermination != nil },
            set: { if !$0 { pendingProcessTermination = nil } }
        )
        return
            content
            .sheet(item: $watchdogEditor) { context in
                WatchdogRuleEditorSheet(
                    initialRule: context.rule,
                    isEditing: context.isEditing,
                    runningProcesses: monitor.mainSnapshot.rows,
                    onSave: { saved in
                        watchdog.addOrUpdateRule(saved)
                        watchdogEditor = nil
                        monitor.notice =
                            context.isEditing ? "已更新守护规则「\(saved.name)」" : "已添加守护规则「\(saved.name)」"
                    },
                    onCancel: {
                        watchdogEditor = nil
                    }
                )
            }
            .alert(
                "删除「\(pendingStorageDelete?.name ?? "")」？",
                isPresented: storageAlertPresented,
                presenting: pendingStorageDelete
            ) { target in
                storageDeleteAlertButtons(for: target)
            } message: { target in
                Text(
                    "\(target.size.storageSize) · \(target.path.map { StorageScanEngine.shortDisplayPath($0) } ?? target.subtitle)\n可选择「移入废纸篓」保留撤销余地，或「直接彻底删除」立即释放磁盘空间。"
                )
            }
            .alert(
                "结束进程「\(pendingProcessTermination?.name ?? "")」？",
                isPresented: terminationAlertPresented,
                presenting: pendingProcessTermination
            ) { target in
                processTerminationAlertButtons(for: target)
            } message: { target in
                Text("PID \(target.pid) · 「正常退出」会请求进程安全保存后退出；若进程无响应，可选择「强制结束」（未保存数据可能丢失）。")
            }
    }

    @ViewBuilder
    private func storageDeleteAlertButtons(for target: StorageEntry) -> some View {
        let isInTrash =
            target.path.map {
                StorageDeleteGuard.normalize($0)
                    .hasPrefix(StorageDeleteGuard.normalize(NSHomeDirectory()) + "/.Trash/")
            } == true
        if !isInTrash {
            Button("移入废纸篓（可恢复）") {
                pendingStorageDelete = nil
                deleteStorageEntry(target, mode: .moveToTrash)
            }
        }
        Button(isInTrash ? "立即彻底删除" : "直接彻底删除（立即释放）", role: .destructive) {
            pendingStorageDelete = nil
            deleteStorageEntry(target, mode: .deletePermanently)
        }
        Button("取消", role: .cancel) {
            pendingStorageDelete = nil
        }
    }

    @ViewBuilder
    private func processTerminationAlertButtons(for target: ProcessTerminationTarget) -> some View {
        Button("正常退出") {
            pendingProcessTermination = nil
            terminateProcess(target, mode: .graceful)
        }
        Button("强制结束", role: .destructive) {
            pendingProcessTermination = nil
            terminateProcess(target, mode: .force)
        }
        Button("取消", role: .cancel) {
            pendingProcessTermination = nil
        }
    }

    // MARK: - 左侧毛玻璃导航边栏

    private func sidebar(snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("系统监控")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)

            ForEach(DashboardSection.allCases) { section in
                SidebarMetricRow(
                    section: section,
                    selected: monitor.section == section,
                    snapshot: snapshot,
                    monitor: monitor,
                    watchdog: watchdog
                ) {
                    monitor.selectSection(section)
                }
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 12)

            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(height: 0.75)
                .padding(.horizontal, 12)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(
                            snapshot.timestamp != nil
                                ? Theme.statusGood(for: scheme)
                                : Color.secondary.opacity(0.45)
                        )
                        .frame(width: 6, height: 6)
                    Text("MacTask")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("v\(updater.currentVersion.description)")
                        .font(.system(size: 10.5, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                UpdateFooterControl(updater: updater)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 右侧全幅专注内容区

    private func sectionAccent(for snapshot: Snapshot) -> Color {
        switch monitor.section {
        case .cpu: Theme.metricAccent(.cpu, level: Resource.cpu.loadLevel(snapshot), scheme: scheme)
        case .memory: Theme.metricAccent(.memory, level: Resource.memory.loadLevel(snapshot), scheme: scheme)
        case .energy: Theme.energyAccent(level: snapshot.energy?.loadLevel ?? .normal, scheme: scheme)
        case .storage: Theme.metricAccent(.disk, level: Resource.disk.loadLevel(snapshot), scheme: scheme)
        case .network: Theme.networkAccent(for: scheme)
        case .watchdog: Theme.watchdogAccent(for: scheme)
        }
    }

    private func detailPane(snapshot: Snapshot, rows: [ProcessRow], accent: Color) -> some View {
        let headerTint = sectionAccent(for: snapshot)
        return VStack(spacing: 0) {
            detailHeader(snapshot: snapshot, rows: rows, accent: headerTint)
                .frame(height: 76)
                .background(
                    LinearGradient(
                        colors: [
                            headerTint.opacity(scheme == .dark ? 0.08 : 0.045),
                            headerTint.opacity(0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(height: 0.75)
            let needsStorageDeleteContext =
                monitor.section == .storage
                && ((storage.mode == .categories && !storage.breadcrumbs.isEmpty)
                    || storage.mode == .largeFiles
                    || selectedStorageEntry != nil)
            let storageDeleteContext: StorageDeleteGuard.ValidationContext? =
                needsStorageDeleteContext
                ? StorageDeleteGuard.ValidationContext(
                    runningAppPaths: StorageDeleteGuard.runningAppBundlePaths(from: snapshot.rows),
                    resolveRunningAppSymlinks: false
                )
                : nil
            detailBody(
                snapshot: snapshot, rows: rows, storageDeleteContext: storageDeleteContext)
            inspectorDrawer(
                snapshot: snapshot, accent: headerTint, storageDeleteContext: storageDeleteContext)
            Rectangle()
                .fill(Theme.subtleSeparator(for: scheme))
                .frame(height: 0.75)
            footerBar(snapshot: snapshot, rows: rows)
        }
        .background(Theme.cardFill(for: scheme))
        .animation(.easeOut(duration: 0.16), value: hasActiveInspector)
    }

    @ViewBuilder
    private func detailHeader(snapshot: Snapshot, rows: [ProcessRow], accent: Color) -> some View {
        switch monitor.section {
        case .cpu:
            let level = Resource.cpu.loadLevel(snapshot)
            let gradient = Theme.metricGradient(.cpu, level: level, scheme: scheme)
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: Resource.cpu.symbol, accent: gradient.start, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    Text("CPU 总占用")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Resource.cpu.primaryValue(snapshot))
                            .font(.system(size: 27, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(level == .normal ? .primary : gradient.start)
                        Text(
                            "\(rows.count) 个进程 · 按 \(monitor.order.column.rawValue) \(monitor.order.ascending ? "↑" : "↓")"
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    SmoothSparkline(history: monitor.history, gradient: gradient)
                        .frame(width: 248, height: 32)
                    Text("近 60 秒负载走势")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 20)

        case .memory:
            let level = Resource.memory.loadLevel(snapshot)
            let gradient = Theme.metricGradient(.memory, level: level, scheme: scheme)
            let ratioText = snapshot.memory.map { percent($0.ratio * 100) } ?? "—"
            let freeText = snapshot.memory.map { "可用 \($0.remaining.memorySize)" } ?? "读取中"
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: Resource.memory.symbol, accent: gradient.start, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("物理内存占用")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        memoryReclaimInlineTag(accent: gradient.start)
                    }
                    .frame(height: 17, alignment: .leading)
                    HStack(alignment: .center, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Resource.memory.primaryValue(snapshot))
                                .font(.system(size: 27, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(level == .normal ? .primary : gradient.start)
                            if let total = Resource.memory.secondaryValue(snapshot) {
                                Text(total)
                                    .font(.system(size: 14, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        MemoryReclaimControl(
                            state: memoryReclaimer.state,
                            accent: gradient.start,
                            onTrigger: { triggerMemoryReclaim() },
                            onCancel: { memoryReclaimer.cancel() },
                            onDismiss: { memoryReclaimer.dismissResult() }
                        )
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(freeText)
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                        Text("已用 \(ratioText)")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(gradient.start)
                    }
                    Meter(
                        value: Resource.memory.fraction(snapshot), gradient: gradient, height: 7.5,
                        showTicks: true, shimmering: memoryReclaimer.isRunning
                    )
                    .frame(width: 230)
                }
            }
            .animation(
                memoryReclaimer.state != .idle ? .easeInOut(duration: 0.32) : nil,
                value: snapshot.memory?.used
            )
            .animation(.easeInOut(duration: 0.22), value: memoryReclaimer.state)
            .padding(.horizontal, 20)

        case .energy:
            let reading = snapshot.energy
            let level = reading?.loadLevel ?? .normal
            let gradient = Theme.energyGradient(level: level, scheme: scheme)
            let peakWatts = max(20.0, (monitor.energyHistory.map(\.value).max() ?? 0) * 1.15)
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: "bolt.fill", accent: gradient.start, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("整机实时功耗")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        if let reading {
                            Text(reading.powerSourceKind.sourceLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                            if reading.isLowPowerModeEnabled {
                                MetricPillBadge(text: "低电量模式", accent: .orange)
                            }
                            if reading.thermalState.isElevated {
                                MetricPillBadge(text: reading.thermalState.label, accent: .orange)
                            }
                        }
                        if let cycleSummary = snapshot.energyCycleSummary {
                            MetricPillBadge(text: "本轮 · \(cycleSummary.compactBadge)", accent: gradient.start)
                                .help(cycleSummary.columnTooltip)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(reading?.systemPowerWatts.map(EnergyFormat.systemWatts) ?? "—")
                            .font(.system(size: 27, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(level == .normal ? .primary : gradient.start)
                        Text(energyHeaderSubtitle(reading))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(reading?.battery?.estimatedRuntime?.tooltipDetail ?? "系统实时电源与电池遥测")
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    SmoothSparkline(history: monitor.energyHistory, gradient: gradient, maxValue: peakWatts)
                        .frame(width: 248, height: 32)
                    Text(
                        monitor.energyHistory.isEmpty
                            ? "近 60 秒整机功耗走势"
                            : "近 60 秒功耗 · 峰值 \(EnergyFormat.systemWatts(monitor.energyHistory.map(\.value).max() ?? 0))"
                    )
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 20)

        case .storage:
            let level = Resource.disk.loadLevel(snapshot)
            let diskAccent = Theme.metricAccent(.disk, level: level, scheme: scheme)
            let freeText = snapshot.disk.map { "可用 \($0.remaining.compactDiskSize)" } ?? "读取中"
            HStack(alignment: .center, spacing: 12) {
                IconBadge(symbol: Resource.disk.symbol, accent: diskAccent, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("存储空间")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("· \(freeText)")
                            .font(.system(size: 11, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                        storageCleanupInlineTag(accent: diskAccent)
                    }
                    .lineLimit(1)
                    .frame(height: 17, alignment: .leading)
                    HStack(alignment: .center, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(Resource.disk.primaryValue(snapshot))
                                .font(.system(size: 26, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(level == .normal ? .primary : diskAccent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            if let total = Resource.disk.secondaryValue(snapshot) {
                                Text(total)
                                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }

                        StorageCleanupControl(
                            cleaner: storageCleaner,
                            isCleanupMode: storage.mode == .cleanup,
                            accent: diskAccent,
                            onOpenCleanup: {
                                storage.mode = .cleanup
                                storageCleaner.ensureScanned()
                            },
                            onDismissOutcome: {
                                storageCleaner.dismissOutcome()
                            }
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(StorageViewMode.allCases, id: \.self) { mode in
                            let selected = storage.mode == mode
                            Button {
                                storage.mode = mode
                                if mode == .cleanup {
                                    storageCleaner.ensureScanned()
                                }
                            } label: {
                                Text(storageModeCompactTitle(mode))
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(selected ? diskAccent : .secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        selected ? diskAccent.opacity(scheme == .dark ? 0.22 : 0.12) : .clear,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2.5)
                    .background(Theme.wellFill(for: scheme), in: Capsule())

                    if storage.mode == .cleanup ? storageCleaner.scanning : storage.scanning {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            if storage.mode != .cleanup {
                                Text("\(Int((storage.progress * 100).rounded()))%")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Button("停止") {
                                if storage.mode == .cleanup {
                                    storageCleaner.cancel()
                                } else {
                                    storage.cancelScan()
                                }
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Theme.wellFill(for: scheme), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    } else {
                        Button {
                            if storage.mode == .cleanup {
                                storageCleaner.rescan()
                            } else {
                                storage.rescan()
                                storageCleaner.rescan()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("重扫")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(hoverRescan ? .primary : .secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                hoverRescan ? Theme.hoverFill(for: scheme) : Theme.wellFill(for: scheme),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hoverRescan = $0 }
                        .help("重新扫描存储分布与可清理空间")
                    }
                }
            }
            .padding(.horizontal, 20)

        case .network:
            let status = monitor.mainStatus
            let downColor = Theme.downloadColor(for: scheme)
            let upColor = Theme.uploadColor(for: scheme)
            let activeApps = (networkMonitor?.filtered(query: monitor.query) ?? []).filter { $0.totalRate > 0 }
                .count
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: "arrow.up.arrow.down", accent: accent, size: 34, iconSize: 15)
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(downColor)
                            Text("物理网卡下行")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Text(status.download)
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }

                    Rectangle()
                        .fill(Theme.subtleSeparator(for: scheme))
                        .frame(width: 1, height: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(upColor)
                            Text("物理网卡上行")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Text(status.upload)
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 5) {
                    if let networkMonitor {
                        HStack(spacing: 2) {
                            ForEach(NetworkScope.allCases, id: \.self) { scope in
                                let selected = networkMonitor.scope == scope
                                Button {
                                    networkMonitor.scope = scope
                                } label: {
                                    Text(scope.rawValue)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? accent : .secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(
                                            selected ? accent.opacity(scheme == .dark ? 0.22 : 0.12) : .clear,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2.5)
                        .background(Theme.wellFill(for: scheme), in: Capsule())
                        .help("“排除本地回环”包含物理网卡与 TUN 虚拟隧道应用并过滤 lo0")
                    }

                    if networkMonitor?.warmingUp == true {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("正在建立流量基线…")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(activeApps > 0 ? "\(activeApps) 个应用正在传输" : "实时监测中 · 每 2 秒刷新")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 20)

        case .watchdog:
            let wdAccent = Theme.watchdogAccent(for: scheme)
            let stateBadge: (text: String, tint: Color) = {
                if !watchdog.isEnabled { return ("已暂停", .secondary) }
                if watchdog.enabledRuleCount == 0 { return ("待添加规则", .secondary) }
                return (
                    watchdog.isBackgroundPolling ? "后台巡检中" : "实时守护中",
                    Theme.statusGood(for: scheme)
                )
            }()
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: "shield.lefthalf.filled", accent: wdAccent, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("CPU 监控守护")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        MetricPillBadge(text: stateBadge.text, accent: stateBadge.tint)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(watchdog.enabledRuleCount) 条运行中")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        Text("共 \(watchdog.rules.count) 条规则 · 仅对名单内程序生效")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 12)

                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text("总开关")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Toggle("", isOn: $watchdog.isEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }
                    Button {
                        watchdogEditor = WatchdogEditorContext(
                            rule: CPUWatchdogRule(name: ""), isEditing: false)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("新建规则")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(wdAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func energyHeaderSubtitle(_ reading: SystemEnergyReading?) -> String {
        guard let reading else { return "正在读取系统电源数据…" }
        var parts: [String] = []
        if let battery = reading.battery {
            parts.append("\(battery.statusText) \(battery.levelPercent)%")
            if !battery.externalConnected, let mins = battery.displayRemainingMinutes, mins > 0 {
                parts.append("剩 \(EnergyFormat.durationMinutes(mins))")
            }
            if let inputW = reading.adapterInputWatts, battery.externalConnected {
                parts.append("输入 \(EnergyFormat.systemWatts(inputW))")
            }
            if let batW = battery.batteryPowerWatts, abs(batW) >= 0.2 {
                parts.append("电池 \(EnergyFormat.signedWatts(batW))")
            }
            if let health = battery.healthPercent {
                parts.append("健康度 \(health)%")
            }
            if let cycles = battery.cycleCount {
                parts.append("\(cycles) 循环")
            }
        } else {
            parts.append("交流供电")
            parts.append(reading.thermalState.label)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func detailBody(
        snapshot: Snapshot,
        rows: [ProcessRow],
        storageDeleteContext: StorageDeleteGuard.ValidationContext?
    ) -> some View {
        switch monitor.section {
        case .cpu, .memory:
            ProcessTable(
                monitor: monitor, rows: rows, selection: monitor.selection,
                reveal: monitor.reveal, order: monitor.order, actions: processRowActions
            )
            .overlay {
                if let message = snapshot.processError {
                    ContentUnavailableView(message, systemImage: "exclamationmark.triangle")
                } else if snapshot.timestamp == nil {
                    ProgressView("正在读取进程…")
                } else if rows.isEmpty {
                    ContentUnavailableView("没有匹配的进程", systemImage: "magnifyingglass")
                }
            }
        case .energy:
            let energyRows = snapshot.filteredEnergy(query: monitor.query, order: monitor.energyOrder)
            EnergyTable(
                monitor: monitor, rows: energyRows, selection: monitor.selection,
                reveal: monitor.reveal, order: monitor.energyOrder,
                cycleSummary: snapshot.energyCycleSummary, actions: processRowActions
            )
            .overlay {
                if let message = snapshot.processError {
                    ContentUnavailableView(message, systemImage: "exclamationmark.triangle")
                } else if snapshot.timestamp == nil {
                    ProgressView("正在采集进程能耗…")
                } else if energyRows.isEmpty {
                    ContentUnavailableView("没有匹配的进程", systemImage: "magnifyingglass")
                }
            }
        case .storage:
            StorageView(
                analyzer: storage,
                cleaner: storageCleaner,
                selectedEntry: $selectedStorageEntry,
                query: monitor.query,
                deleteContext: storageDeleteContext,
                onRequestDeleteEntry: { entry in
                    pendingStorageDelete = entry
                },
                onCleanupFinished: { outcome in
                    handleStorageDeleteOutcome(outcome)
                }
            )
        case .network:
            if let networkMonitor {
                let physicalTotal = monitor.mainStatus.speed.map { $0.upload + $0.download }
                NetworkView(
                    networkMonitor: networkMonitor,
                    selectedPID: $selectedNetworkPID,
                    physicalTotalRate: physicalTotal,
                    query: monitor.query,
                    onLocatePID: { pid in monitor.locate(pid: pid) },
                    onOpenApp: { row in
                        openProcessApp(pid: row.pid, name: row.name, executablePath: nil, cachedTarget: nil)
                    },
                    onRevealInFinder: { row in
                        let detail = ProcessInspector.inspect(pid: row.pid, fallbackName: row.name)
                        if let path = detail.revealPath {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        } else {
                            monitor.notice = "无法获取 \(row.name) 的文件路径"
                        }
                    },
                    onCopyPath: { row in
                        let detail = ProcessInspector.inspect(pid: row.pid, fallbackName: row.name)
                        if let path = detail.executablePath {
                            copyToPasteboard(path, notice: "已复制 \(row.name) 的路径")
                        } else {
                            monitor.notice = "无法获取 \(row.name) 的可执行路径"
                        }
                    },
                    onCopyPID: { pid in
                        copyToPasteboard(String(pid), notice: "已复制 PID \(pid)")
                    },
                    onAddToWatchdog: { row in
                        let detail = ProcessInspector.inspect(pid: row.pid, fallbackName: row.name)
                        guard detail.canTerminate else {
                            monitor.notice = detail.terminationBlockReason ?? "无法为该进程创建守护规则"
                            return
                        }
                        watchdogEditor = WatchdogEditorContext(
                            rule: CPUWatchdogRule.draft(from: detail), isEditing: false)
                    },
                    onRequestTerminate: { row in
                        let detail = ProcessInspector.inspect(pid: row.pid, fallbackName: row.name)
                        guard detail.canTerminate else {
                            monitor.notice = detail.terminationBlockReason ?? "无法结束该进程"
                            return
                        }
                        pendingProcessTermination = ProcessTerminationTarget(
                            pid: detail.pid,
                            name: detail.name,
                            expectedStartMicros: row.processID?.start ?? detail.startMicros
                        )
                    }
                )
            } else {
                ProgressView("正在准备网速监控…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .watchdog:
            WatchdogView(
                watchdog: watchdog,
                monitor: monitor,
                query: monitor.query,
                onAddRule: {
                    watchdogEditor = WatchdogEditorContext(
                        rule: CPUWatchdogRule(name: ""), isEditing: false)
                },
                onEditRule: { rule in
                    watchdogEditor = WatchdogEditorContext(rule: rule, isEditing: true)
                }
            )
        }
    }

    private var hasActiveInspector: Bool {
        switch monitor.section {
        case .cpu, .memory, .energy: return inspectedProcess != nil && monitor.selection != nil
        case .storage: return inspectedStorage != nil && selectedStorageEntry != nil
        case .network: return inspectedProcess != nil && selectedNetworkPID != nil
        case .watchdog: return false
        }
    }

    @ViewBuilder
    private func inspectorDrawer(
        snapshot: Snapshot,
        accent: Color,
        storageDeleteContext: StorageDeleteGuard.ValidationContext?
    ) -> some View {
        switch monitor.section {
        case .cpu, .memory, .energy:
            if let selection = monitor.selection, let detail = inspectedProcess {
                let row = snapshot.rows.first { $0.id == selection }
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
                    ProcessDetailDrawer(
                        detail: detail,
                        processRow: row,
                        networkRow: nil,
                        virtualTraffic: false,
                        accent: accent,
                        onOpenApp: { target in
                            openProcessApp(
                                pid: detail.pid, name: detail.name,
                                executablePath: detail.executablePath, cachedTarget: target)
                        },
                        onLocateProcess: nil,
                        onAddToWatchdog: {
                            watchdogEditor = WatchdogEditorContext(
                                rule: CPUWatchdogRule.draft(from: detail), isEditing: false)
                        },
                        onRequestTerminate: { target in pendingProcessTermination = target },
                        onClose: { monitor.selection = nil }
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .storage:
            if let entry = selectedStorageEntry, let detail = inspectedStorage {
                let visibleList = storage.mode == .largeFiles ? storage.largeFiles : storage.currentItems
                let total = visibleList.reduce(UInt64(0)) { $0 &+ $1.size }
                let share = total > 0 ? Double(entry.size) / Double(total) : nil
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
                    StorageDetailDrawer(
                        detail: detail,
                        shareFraction: share,
                        deleteContext: storageDeleteContext,
                        onDrillDown: entry.canDrillDown
                            ? {
                                selectedStorageEntry = nil
                                storage.drillInto(entry)
                            } : nil,
                        onAuthorize: entry.accessDenied ? { storage.openFullDiskAccessSettings() } : nil,
                        onDelete: {
                            pendingStorageDelete = entry
                        },
                        onClose: { selectedStorageEntry = nil }
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .network:
            if let pid = selectedNetworkPID, let detail = inspectedProcess {
                let netRow = networkMonitor?.rows.first { $0.pid == pid }
                let procRow = snapshot.rows.first { $0.id.pid == pid }
                let physicalTotal = monitor.mainStatus.speed.map { $0.upload + $0.download }
                let isVirtual = netRow?.isLikelyVirtualTraffic(physicalTotalRate: physicalTotal) ?? false
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
                    ProcessDetailDrawer(
                        detail: detail,
                        processRow: procRow,
                        networkRow: netRow,
                        virtualTraffic: isVirtual,
                        accent: accent,
                        onOpenApp: { target in
                            openProcessApp(
                                pid: detail.pid, name: detail.name,
                                executablePath: detail.executablePath, cachedTarget: target)
                        },
                        onLocateProcess: {
                            selectedNetworkPID = nil
                            monitor.locate(pid: pid)
                        },
                        onAddToWatchdog: {
                            watchdogEditor = WatchdogEditorContext(
                                rule: CPUWatchdogRule.draft(from: detail), isEditing: false)
                        },
                        onRequestTerminate: { target in pendingProcessTermination = target },
                        onClose: { selectedNetworkPID = nil }
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .watchdog:
            EmptyView()
        }
    }

    private func clearCurrentSelection() {
        switch monitor.section {
        case .cpu, .memory, .energy: monitor.selection = nil
        case .storage: selectedStorageEntry = nil
        case .network: selectedNetworkPID = nil
        case .watchdog: break
        }
    }

    private func triggerMemoryReclaim() {
        memoryReclaimer.start(
            onStart: {
                monitor.setMemoryReclaimActive(true)
            },
            onComplete: { outcome in
                monitor.applyReclaimedMemory(outcome?.after.capacity)
            }
        )
    }

    @ViewBuilder
    private func memoryReclaimInlineTag(accent: Color) -> some View {
        switch memoryReclaimer.state {
        case .idle:
            EmptyView()
        case .running:
            Text("正在安全整理缓存…")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(accent)
                .transition(.opacity)
        case .finished(let outcome):
            if let summary = outcome.deltaSummary {
                let tint: Color =
                    switch outcome.kind {
                    case .reclaimedUsed, .refreshedCache: Theme.statusGood(for: scheme)
                    case .skippedHighPressure: .orange
                    case .alreadyOptimal, .cancelled: .secondary
                    }
                Text(summary)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(tint.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
                    .help(outcome.tooltipText)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        case .failed(let message):
            Text(message)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.orange)
                .transition(.opacity)
        }
    }

    private var processRowActions: ProcessRowActions {
        ProcessRowActions(
            onOpenApp: { row, cachedTarget in
                openProcessApp(
                    pid: row.id.pid, name: row.name,
                    executablePath: row.executablePath, cachedTarget: cachedTarget)
            },
            onRevealInFinder: { path in
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            },
            onCopyPath: { path, name in
                copyToPasteboard(path, notice: "已复制 \(name) 的路径")
            },
            onCopyPID: { pid in
                copyToPasteboard(String(pid), notice: "已复制 PID \(pid)")
            },
            onAddToWatchdog: { detail in
                watchdogEditor = WatchdogEditorContext(
                    rule: CPUWatchdogRule.draft(from: detail), isEditing: false)
            },
            onRequestTerminate: { target in
                pendingProcessTermination = target
            }
        )
    }

    private func openProcessApp(
        pid: Int32,
        name: String,
        executablePath: String?,
        cachedTarget: ProcessAppTarget?
    ) {
        Task { @MainActor in
            let result: ProcessAppOpenResult
            if let cachedTarget {
                result = await ProcessAppLauncher.live.open(cachedTarget)
            } else {
                result = await ProcessAppLauncher.live.openProcess(
                    pid: pid, executablePath: executablePath)
            }
            switch result {
            case .opened:
                monitor.notice = nil
            case .alreadyCurrentApp(let appName):
                monitor.notice = "当前已在 \(appName) 窗口中"
            case .noAssociatedApp:
                monitor.notice = "\(name) 为后台进程，无对应软件窗口"
            case .failed(let reason):
                monitor.notice = "打开 \(name) 失败：\(reason)"
            }
        }
    }

    private func copyToPasteboard(_ text: String, notice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        monitor.notice = notice
    }

    private func terminateProcess(_ target: ProcessTerminationTarget, mode: ProcessTerminationMode) {
        let result = ProcessTerminator.live.terminate(target, mode: mode)
        switch result {
        case .signalSent(let sentMode):
            monitor.notice =
                sentMode == .force
                ? "已向 \(target.name) (PID \(target.pid)) 发送强制结束信号"
                : "已向 \(target.name) (PID \(target.pid)) 发送退出信号"
            Task {
                var exited = false
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if !ProcessTerminator.live.isAlive(
                        pid: target.pid, expectedStartMicros: target.expectedStartMicros)
                    {
                        exited = true
                        break
                    }
                }
                if exited {
                    if selectedNetworkPID == target.pid { selectedNetworkPID = nil }
                    let doneText =
                        sentMode == .force
                        ? "已强制结束 \(target.name) (PID \(target.pid))"
                        : "已结束 \(target.name) (PID \(target.pid))"
                    monitor.markProcessTerminated(
                        pid: target.pid, expectedStartMicros: target.expectedStartMicros, message: doneText)
                    refreshInspector()
                } else if sentMode == .graceful {
                    monitor.notice = "已请求退出 \(target.name) (PID \(target.pid))；若无响应可选择强制结束"
                }
            }
        case .alreadyExited:
            if selectedNetworkPID == target.pid { selectedNetworkPID = nil }
            monitor.markProcessTerminated(
                pid: target.pid, expectedStartMicros: target.expectedStartMicros,
                message: "\(target.name) (PID \(target.pid)) 已退出")
            refreshInspector()
        case .permissionDenied:
            monitor.notice = "权限不足，无法结束 \(target.name) (PID \(target.pid))"
        case .protectedProcess(let reason):
            monitor.notice = reason
        case .failed(let reason):
            monitor.notice = "结束 \(target.name) 失败：\(reason)"
        }
    }

    private func refreshInspector() {
        switch monitor.section {
        case .cpu, .memory, .energy:
            guard let selection = monitor.selection else {
                inspectedProcess = nil
                return
            }
            let name = monitor.snapshot.rows.first { $0.id == selection }?.name ?? "PID \(selection.pid)"
            inspectedProcess = ProcessInspector.inspect(pid: selection.pid, fallbackName: name)
        case .network:
            guard let pid = selectedNetworkPID else {
                inspectedProcess = nil
                return
            }
            let name =
                networkMonitor?.rows.first { $0.pid == pid }?.name
                ?? monitor.snapshot.rows.first { $0.id.pid == pid }?.name
                ?? "PID \(pid)"
            inspectedProcess = ProcessInspector.inspect(pid: pid, fallbackName: name)
        case .storage:
            guard let entry = selectedStorageEntry else {
                inspectedStorage = nil
                return
            }
            inspectedStorage = StorageInspector.inspect(entry)
        case .watchdog:
            inspectedProcess = nil
            inspectedStorage = nil
        }
    }

    private func footerBar(snapshot: Snapshot, rows: [ProcessRow]) -> some View {
        HStack(spacing: 10) {
            Text(footerSummary(snapshot: snapshot, rows: rows))
                .monospacedDigit()

            if !monitor.query.isEmpty {
                HStack(spacing: 4) {
                    Text("筛选：\(monitor.query)").lineLimit(1)
                    Button {
                        monitor.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(Theme.metricAccent(.cpu, scheme: scheme))
            }

            if let notice = monitor.notice {
                Button {
                    monitor.notice = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                        Text(notice).lineLimit(1)
                        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(
                            .tertiary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(scheme == .dark ? 0.16 : 0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if !snapshot.warnings.isEmpty {
                let warnings = snapshot.warnings.joined(separator: " · ")
                Label(warnings, systemImage: "exclamationmark.circle")
                    .lineLimit(1)
                    .help(warnings)
            }
            if let time = footerTimestamp(snapshot: snapshot) {
                Text("更新于 \(time.formatted(date: .omitted, time: .standard))")
                    .monospacedDigit()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func searchField(accent: Color) -> some View {
        HStack(spacing: 5.5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(searching ? accent : .secondary)
            ToolbarSearchInput(
                text: $monitor.query,
                isFocused: $searching,
                placeholder: searchPlaceholder,
                focusToken: monitor.searchFocusToken
            )
            .frame(height: 16)
            if !monitor.query.isEmpty {
                Button {
                    monitor.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            } else if !searching {
                Text("⌘F")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(
            Theme.wellFill(for: scheme),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    searching ? accent.opacity(0.6) : Theme.subtleSeparator(for: scheme),
                    lineWidth: searching ? 1.1 : 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onTapGesture {
            monitor.requestSearchFocus()
        }
        .frame(width: 220)
    }

    private var searchPlaceholder: String {
        switch monitor.section {
        case .cpu, .memory, .energy: "搜索进程名或 PID"
        case .storage: "搜索目录、分类或文件名"
        case .network: "搜索联网应用名或 PID"
        case .watchdog: "搜索守护规则或路径"
        }
    }

    private func footerSummary(snapshot: Snapshot, rows: [ProcessRow]) -> String {
        switch monitor.section {
        case .cpu, .memory:
            return "\(rows.count) 个进程"
        case .energy:
            let energyCount = snapshot.filteredEnergy(
                query: monitor.query, order: monitor.energyOrder
            ).count
            let windowText = EnergyFormat.windowDuration(snapshot.energyWindowSeconds)
            if let cycleDesc = snapshot.energyCycleSummary?.footerDescription {
                return "\(energyCount) 个进程 · \(cycleDesc) · 1h（\(windowText)）· 不含屏幕与受限进程"
            }
            return "\(energyCount) 个进程 · 1h能耗（\(windowText)）· 不含屏幕与受限系统进程"
        case .storage:
            if storage.mode == .cleanup {
                return "共 \(storageCleaner.categories.count) 组可清理项 · 已选 \(storageCleaner.selectedCount) 项"
            }
            if storage.mode == .largeFiles {
                let count = storage.filteredLargeFiles(query: monitor.query).count
                return "\(count) 个大文件（\(storage.largeSizeFilter.rawValue)）"
            }
            return "\(storage.currentItems.count) 项存储统计"
        case .network:
            let count = networkMonitor?.filtered(query: monitor.query).count ?? 0
            return "\(count) 个联网应用"
        case .watchdog:
            return "\(watchdog.enabledRuleCount) 条规则启用 · 历史记录 \(watchdog.events.count) 条"
        }
    }

    private func footerTimestamp(snapshot: Snapshot) -> Date? {
        switch monitor.section {
        case .cpu, .memory, .energy: snapshot.timestamp
        case .storage: storage.lastScannedAt ?? snapshot.timestamp
        case .network: networkMonitor?.updatedAt ?? snapshot.timestamp
        case .watchdog: watchdog.latestEvent?.timestamp ?? snapshot.timestamp
        }
    }

    private func ensureNetworkMonitor() {
        guard networkMonitor == nil else { return }
        let monitorRef = monitor
        networkMonitor = ProcessNetworkMonitor(
            knownProcessesProvider: {
                var map = [Int32: (id: ProcessID, name: String)]()
                map.reserveCapacity(monitorRef.snapshot.rows.count)
                for row in monitorRef.snapshot.rows {
                    map[row.id.pid] = (row.id, row.name)
                }
                return map
            }
        )
    }

    private func syncSectionWorkers() {
        ensureNetworkMonitor()
        if monitor.mainVisible && monitor.section == .storage {
            storage.ensureScanned()
            storageCleaner.ensureScanned()
        }
        if monitor.mainVisible && monitor.section == .network {
            networkMonitor?.start()
        } else {
            networkMonitor?.stop()
        }
    }

    private func storageModeCompactTitle(_ mode: StorageViewMode) -> String {
        switch mode {
        case .categories: "分类分布"
        case .largeFiles: "大文件"
        case .cleanup: "清理"
        }
    }

    @ViewBuilder
    private func storageCleanupInlineTag(accent: Color) -> some View {
        if storageCleaner.cleaning {
            Text("正在安全清理…")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(accent)
        } else if let outcome = storageCleaner.lastOutcome {
            let tint: Color = outcome.deletedCount > 0 ? Theme.statusGood(for: scheme) : .orange
            Text(outcome.summaryText)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }

    private func deleteStorageEntry(_ entry: StorageEntry, mode: StorageDeleteMode) {
        guard let path = entry.path else { return }
        storageCleaner.deleteSingle(path: path, name: entry.name, size: entry.size, mode: mode) { outcome in
            handleStorageDeleteOutcome(outcome)
        }
    }

    private func handleStorageDeleteOutcome(_ outcome: StorageDeleteOutcome) {
        if !outcome.deletedPaths.isEmpty {
            let deletedSet = Set(outcome.deletedPaths)
            storage.applyDeletedPaths(deletedSet)
            if DeletedPathMatcher(paths: outcome.deletedPaths).matches(selectedStorageEntry?.path) {
                selectedStorageEntry = nil
            }
        }
        monitor.notice = outcome.summaryText
    }
}

// 仅在网络侧边栏项内单独订阅 mainStatus，避免每 1 秒网速刷新触发整个 Dashboard 重建与进程表重绘。
private struct SidebarNetworkHeaderValue: View {
    let monitor: Monitor
    let selected: Bool
    let accent: Color

    var body: some View {
        let text: String = {
            guard let speed = monitor.mainStatus.speed else { return "—" }
            return NetworkSpeed.format(speed.upload + speed.download)
        }()
        Text(text)
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(selected ? accent : .primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct SidebarNetworkSubtitle: View {
    let monitor: Monitor

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let status = monitor.mainStatus
        let downColor = Theme.downloadColor(for: scheme)
        let upColor = Theme.uploadColor(for: scheme)
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(downColor)
                Text(status.download)
            }
            HStack(spacing: 2) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(upColor)
                Text(status.upload)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10, weight: .medium, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.leading, 29)
    }
}

private struct SidebarMetricRow: View {
    let section: DashboardSection
    let selected: Bool
    let snapshot: Snapshot
    let monitor: Monitor
    let watchdog: CPUWatchdogController
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let info = metricStyle
        let sectionAccent = info.gradient.start

        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    IconBadge(
                        symbol: section.symbol,
                        accent: sectionAccent,
                        size: 22,
                        iconSize: 10.5
                    )
                    Text(section.rawValue)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? .primary : Color.primary.opacity(0.86))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    if section == .network {
                        SidebarNetworkHeaderValue(monitor: monitor, selected: selected, accent: sectionAccent)
                    } else {
                        Text(primaryReadout)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(selected || info.alert ? sectionAccent : .primary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if section == .network {
                    SidebarNetworkSubtitle(monitor: monitor)
                } else if section == .watchdog {
                    Text(secondaryReadout)
                        .font(.system(size: 10, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.leading, 29)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        GeometryReader { proxy in
                            let clamped = min(1, max(0, info.fraction ?? 0))
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.trackFill(for: scheme))
                                if clamped > 0 {
                                    Capsule()
                                        .fill(info.gradient.linear)
                                        .opacity(selected || info.alert ? 1.0 : 0.72)
                                        .frame(width: max(4, proxy.size.width * clamped))
                                }
                            }
                        }
                        .frame(height: 4)

                        Text(secondaryReadout)
                            .font(.system(size: 10, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .padding(.leading, 29)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8.5)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.sidebarSelectionFill(for: scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(sectionAccent.opacity(scheme == .dark ? 0.12 : 0.055))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(sectionAccent.opacity(scheme == .dark ? 0.38 : 0.28), lineWidth: 0.9)
                        )
                        .shadow(color: Theme.cardShadow(for: scheme), radius: 3, x: 0, y: 1)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.hoverFill(for: scheme))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    private var primaryReadout: String {
        switch section {
        case .cpu:
            return Resource.cpu.primaryValue(snapshot)
        case .memory:
            return snapshot.memory.map { "\(Int(($0.ratio * 100).rounded()))%" } ?? "—"
        case .energy:
            return snapshot.energy?.systemPowerWatts.map(EnergyFormat.systemWatts) ?? "—"
        case .storage:
            return snapshot.disk.map { "\(Int(($0.ratio * 100).rounded()))%" } ?? "—"
        case .network:
            return "—"
        case .watchdog:
            guard watchdog.isEnabled else { return "暂停" }
            return "\(watchdog.enabledRuleCount) 条"
        }
    }

    private var secondaryReadout: String {
        switch section {
        case .cpu:
            return "近 60 秒负载"
        case .memory:
            return snapshot.memory.map { "\($0.used.memorySize) / \($0.total.memorySize)" } ?? "读取中"
        case .energy:
            if let battery = snapshot.energy?.battery {
                return battery.compactBadgeText
            }
            return snapshot.energy?.thermalState.label ?? "读取中"
        case .storage:
            return snapshot.disk.map { "剩 \($0.remaining.compactDiskSize) / \($0.total.compactDiskSize)" }
                ?? "读取中"
        case .network:
            return ""
        case .watchdog:
            if !watchdog.isEnabled { return "总开关已关闭" }
            if watchdog.enabledRuleCount == 0 { return "点击添加规则" }
            return watchdog.isBackgroundPolling ? "后台低功耗巡检" : "实时监控白名单"
        }
    }

    private var metricStyle: (fraction: Double?, gradient: GradientPair, alert: Bool) {
        switch section {
        case .cpu:
            let level = Resource.cpu.loadLevel(snapshot)
            return (
                Resource.cpu.fraction(snapshot), Theme.metricGradient(.cpu, level: level, scheme: scheme),
                level != .normal
            )
        case .memory:
            let level = Resource.memory.loadLevel(snapshot)
            return (
                Resource.memory.fraction(snapshot), Theme.metricGradient(.memory, level: level, scheme: scheme),
                level != .normal
            )
        case .energy:
            let level = snapshot.energy?.loadLevel ?? .normal
            return (
                snapshot.energy?.powerFraction(), Theme.energyGradient(level: level, scheme: scheme),
                level != .normal
            )
        case .storage:
            let level = Resource.disk.loadLevel(snapshot)
            return (
                Resource.disk.fraction(snapshot), Theme.metricGradient(.disk, level: level, scheme: scheme),
                level != .normal
            )
        case .network:
            let net = Theme.networkAccent(for: scheme)
            return (nil, GradientPair(start: net, end: Theme.downloadColor(for: scheme)), false)
        case .watchdog:
            let wd = Theme.watchdogAccent(for: scheme)
            return (nil, GradientPair(start: wd, end: wd.opacity(0.8)), false)
        }
    }
}

private struct StorageCleanupControl: View {
    let cleaner: StorageCleaner
    let isCleanupMode: Bool
    let accent: Color
    let onOpenCleanup: () -> Void
    let onDismissOutcome: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        if cleaner.cleaning {
            HStack(spacing: 4.5) {
                SpinningReclaimIcon(color: accent)
                Text("清理中 \(Int((cleaner.cleanProgress * 100).rounded()))%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 9.5)
            .padding(.vertical, 4.5)
            .background(accent.opacity(scheme == .dark ? 0.22 : 0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(accent.opacity(0.42), lineWidth: 0.85))
        } else if let outcome = cleaner.lastOutcome, outcome.deletedCount > 0 {
            let tint = Theme.statusGood(for: scheme)
            Button(action: onDismissOutcome) {
                HStack(spacing: 4.5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(outcome.pillText)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(tint)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(tint.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(0.36), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help(outcome.summaryText)
        } else {
            let reclaimable = cleaner.totalReclaimableBytes
            let title: String = {
                if cleaner.scanning && cleaner.lastScannedAt == nil { return "扫描垃圾…" }
                if reclaimable > 0 { return "空间清理 · \(reclaimable.compactDiskSize)" }
                return "空间清理"
            }()
            Button(action: onOpenCleanup) {
                HStack(spacing: 4.5) {
                    if cleaner.scanning && cleaner.lastScannedAt == nil {
                        SpinningReclaimIcon(color: accent)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(isCleanupMode ? .white : accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background {
                    if isCleanupMode {
                        Capsule().fill(accent.gradient)
                    } else {
                        Capsule().fill(
                            accent.opacity(
                                hovered ? (scheme == .dark ? 0.28 : 0.18) : (scheme == .dark ? 0.18 : 0.11))
                        )
                    }
                }
                .overlay(
                    Capsule()
                        .strokeBorder(
                            accent.opacity(isCleanupMode ? 0.6 : (hovered ? 0.48 : 0.28)),
                            lineWidth: isCleanupMode ? 0.9 : 0.75
                        )
                )
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .help("扫描并清理废纸篓、应用缓存、日志、旧安装包与开发构建缓存")
        }
    }
}

private struct MemoryReclaimControl: View {
    let state: MemoryReclaimer.State
    let accent: Color
    let onTrigger: () -> Void
    let onCancel: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        switch state {
        case .idle:
            Button(action: onTrigger) {
                HStack(spacing: 4.5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("释放内存")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(
                    accent.opacity(hovered ? (scheme == .dark ? 0.26 : 0.16) : (scheme == .dark ? 0.16 : 0.10)),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(accent.opacity(hovered ? 0.44 : 0.24), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .help("安全触发内核缓存清理与冷页压缩，无需管理员权限")

        case .running(let progress):
            Button(action: onCancel) {
                HStack(spacing: 4.5) {
                    SpinningReclaimIcon(color: accent)
                    Text("释放中 \(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(accent.opacity(scheme == .dark ? 0.20 : 0.13), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(accent.opacity(0.42), lineWidth: 0.85)
                )
            }
            .buttonStyle(.plain)
            .help("点击取消当前内存释放")

        case .finished(let outcome):
            let style = resultStyle(for: outcome.kind)
            Button(action: onDismiss) {
                HStack(spacing: 4.5) {
                    Image(systemName: style.symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(outcome.pillText)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(style.tint)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(style.tint.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(style.tint.opacity(0.34), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .help(outcome.tooltipText)

        case .failed(let message):
            Button(action: onDismiss) {
                HStack(spacing: 4.5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(message)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(Color.orange.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.orange.opacity(0.34), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .help("点击关闭提示")
        }
    }

    private func resultStyle(for kind: MemoryReclaimOutcome.Kind) -> (symbol: String, tint: Color) {
        switch kind {
        case .reclaimedUsed, .refreshedCache:
            return ("checkmark.circle.fill", Theme.statusGood(for: scheme))
        case .alreadyOptimal, .cancelled:
            return ("checkmark.circle", .secondary)
        case .skippedHighPressure:
            return ("exclamationmark.triangle.fill", .orange)
        }
    }
}

private struct SpinningReclaimIcon: View {
    let color: Color
    @State private var rotating = false

    var body: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                    rotating = true
                }
            }
    }
}

// NSToolbar 宿主视图与窗口 contentView 分属不同 AppKit 响应链，用原生 NSTextField 确保 ⌘F 跨视图稳定聚焦。
private final class FocusAwareTextField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }
}

private struct ToolbarSearchInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let placeholder: String
    let focusToken: Int

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> FocusAwareTextField {
        let field = FocusAwareTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        let coordinator = context.coordinator
        field.onFocusChange = { focused in
            coordinator.parent.isFocused = focused
        }
        coordinator.lastFocusToken = focusToken
        return field
    }

    func updateNSView(_ field: FocusAwareTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ToolbarSearchInput
        var lastFocusToken = 0

        init(parent: ToolbarSearchInput) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.isFocused = true
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.isFocused = false
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.text = ""
                if let field = control as? NSTextField {
                    field.stringValue = ""
                }
                control.window?.makeFirstResponder(nil)
                parent.isFocused = false
                return true
            }
            return false
        }
    }
}
