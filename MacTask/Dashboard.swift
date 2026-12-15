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

struct Dashboard: View {
    @Bindable var monitor: Monitor
    let updater: Updater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searching: Bool
    @State private var storage = StorageAnalyzer()
    @State private var networkMonitor: ProcessNetworkMonitor?
    @State private var hoverRescan = false
    @State private var selectedStorageEntry: StorageEntry?
    @State private var selectedNetworkPID: Int32?
    @State private var inspectedProcess: ProcessDetail?
    @State private var inspectedStorage: StorageDetail?

    var body: some View {
        let snapshot = monitor.snapshot
        let rows = snapshot.filtered(query: monitor.query, order: monitor.order)
        let accent = Theme.metricAccent(.cpu, scheme: scheme)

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
            Button("搜索") { searching = true }
                .keyboardShortcut("f").opacity(0).accessibilityHidden(true)
            Button("收起详情") { clearCurrentSelection() }
                .keyboardShortcut(.escape, modifiers: []).opacity(0).accessibilityHidden(true)
        }
        .onAppear {
            monitor.openMainWindow = { openWindow(id: "main") }
            ensureNetworkMonitor()
            syncSectionWorkers()
            refreshInspector()
        }
        .onDisappear {
            networkMonitor?.stop()
            storage.cancelScan()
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
        .onChange(of: monitor.snapshot.timestamp) { _, _ in
            if monitor.section.isProcessList && monitor.selection != nil {
                refreshInspector()
            } else if monitor.section == .network && selectedNetworkPID != nil {
                refreshInspector()
            }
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
                    status: monitor.status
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
        case .storage: Theme.metricAccent(.disk, level: Resource.disk.loadLevel(snapshot), scheme: scheme)
        case .network: Theme.networkAccent(for: scheme)
        }
    }

    private func detailPane(snapshot: Snapshot, rows: [ProcessRow], accent: Color) -> some View {
        let headerTint = sectionAccent(for: snapshot)
        return VStack(spacing: 0) {
            detailHeader(snapshot: snapshot, rows: rows, accent: headerTint)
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
            detailBody(snapshot: snapshot, rows: rows)
            inspectorDrawer(snapshot: snapshot, accent: headerTint)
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
                VStack(alignment: .trailing, spacing: 4) {
                    SmoothSparkline(history: monitor.history, gradient: gradient)
                        .frame(width: 248, height: 42)
                    Text("近 60 秒负载走势")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

        case .memory:
            let level = Resource.memory.loadLevel(snapshot)
            let gradient = Theme.metricGradient(.memory, level: level, scheme: scheme)
            let ratioText = snapshot.memory.map { percent($0.ratio * 100) } ?? "—"
            let freeText = snapshot.memory.map { "可用 \($0.remaining.memorySize)" } ?? "读取中"
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: Resource.memory.symbol, accent: gradient.start, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    Text("物理内存占用")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Resource.memory.primaryValue(snapshot))
                            .font(.system(size: 27, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(level == .normal ? .primary : gradient.start)
                        if let total = Resource.memory.secondaryValue(snapshot) {
                            Text(total)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(freeText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                        Text("已用 \(ratioText)")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(gradient.start)
                    }
                    Meter(
                        value: Resource.memory.fraction(snapshot), gradient: gradient, height: 7.5, showTicks: true
                    )
                    .frame(width: 230)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

        case .storage:
            let level = Resource.disk.loadLevel(snapshot)
            let diskAccent = Theme.metricAccent(.disk, level: level, scheme: scheme)
            let freeText = snapshot.disk.map { "可用 \($0.remaining.compactDiskSize)" } ?? "读取中"
            HStack(alignment: .center, spacing: 14) {
                IconBadge(symbol: Resource.disk.symbol, accent: diskAccent, size: 34, iconSize: 15.5)
                VStack(alignment: .leading, spacing: 3) {
                    Text("存储空间")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Resource.disk.primaryValue(snapshot))
                            .font(.system(size: 27, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(level == .normal ? .primary : diskAccent)
                        if let total = Resource.disk.secondaryValue(snapshot) {
                            Text(total)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text("· \(freeText)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 12)

                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        ForEach(StorageViewMode.allCases, id: \.self) { mode in
                            let selected = storage.mode == mode
                            Button {
                                storage.mode = mode
                            } label: {
                                Text(mode.rawValue)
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

                    if storage.scanning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("\(Int((storage.progress * 100).rounded()))%")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Button("停止") { storage.cancelScan() }
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Theme.wellFill(for: scheme), in: Capsule())
                                .buttonStyle(.plain)
                        }
                    } else {
                        Button {
                            storage.rescan()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("重新扫描")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(hoverRescan ? .primary : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                hoverRescan ? Theme.hoverFill(for: scheme) : Theme.wellFill(for: scheme),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hoverRescan = $0 }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

        case .network:
            let status = monitor.status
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

                VStack(alignment: .trailing, spacing: 6) {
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
            .padding(.vertical, 14)
        }
    }

    @ViewBuilder
    private func detailBody(snapshot: Snapshot, rows: [ProcessRow]) -> some View {
        switch monitor.section {
        case .cpu, .memory:
            ProcessTable(
                monitor: monitor, rows: rows, selection: monitor.selection,
                reveal: monitor.reveal, order: monitor.order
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
        case .storage:
            StorageView(analyzer: storage, selectedEntry: $selectedStorageEntry, query: monitor.query)
        case .network:
            if let networkMonitor {
                let physicalTotal = monitor.status.speed.map { $0.upload + $0.download }
                NetworkView(
                    networkMonitor: networkMonitor,
                    selectedPID: $selectedNetworkPID,
                    physicalTotalRate: physicalTotal,
                    query: monitor.query,
                    onLocatePID: { pid in monitor.locate(pid: pid) }
                )
            } else {
                ProgressView("正在准备网速监控…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var hasActiveInspector: Bool {
        switch monitor.section {
        case .cpu, .memory: return inspectedProcess != nil && monitor.selection != nil
        case .storage: return inspectedStorage != nil && selectedStorageEntry != nil
        case .network: return inspectedProcess != nil && selectedNetworkPID != nil
        }
    }

    @ViewBuilder
    private func inspectorDrawer(snapshot: Snapshot, accent: Color) -> some View {
        switch monitor.section {
        case .cpu, .memory:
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
                        onLocateProcess: nil,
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
                        onDrillDown: entry.canDrillDown
                            ? {
                                selectedStorageEntry = nil
                                storage.drillInto(entry)
                            } : nil,
                        onAuthorize: entry.accessDenied ? { storage.openFullDiskAccessSettings() } : nil,
                        onClose: { selectedStorageEntry = nil }
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .network:
            if let pid = selectedNetworkPID, let detail = inspectedProcess {
                let netRow = networkMonitor?.rows.first { $0.pid == pid }
                let procRow = snapshot.rows.first { $0.id.pid == pid }
                let physicalTotal = monitor.status.speed.map { $0.upload + $0.download }
                let isVirtual = netRow?.isLikelyVirtualTraffic(physicalTotalRate: physicalTotal) ?? false
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.subtleSeparator(for: scheme)).frame(height: 0.75)
                    ProcessDetailDrawer(
                        detail: detail,
                        processRow: procRow,
                        networkRow: netRow,
                        virtualTraffic: isVirtual,
                        accent: accent,
                        onLocateProcess: {
                            selectedNetworkPID = nil
                            monitor.locate(pid: pid)
                        },
                        onClose: { selectedNetworkPID = nil }
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func clearCurrentSelection() {
        switch monitor.section {
        case .cpu, .memory: monitor.selection = nil
        case .storage: selectedStorageEntry = nil
        case .network: selectedNetworkPID = nil
        }
    }

    private func refreshInspector() {
        switch monitor.section {
        case .cpu, .memory:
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
        }
    }

    private func footerBar(snapshot: Snapshot, rows: [ProcessRow]) -> some View {
        HStack(spacing: 10) {
            Text(footerSummary(rows: rows))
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
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(searching ? accent : .secondary)
            TextField(searchPlaceholder, text: $monitor.query)
                .font(.system(size: 12.5))
                .textFieldStyle(.plain)
                .focused($searching)
                .onExitCommand {
                    monitor.query = ""
                    searching = false
                }
            if !monitor.query.isEmpty {
                Button {
                    monitor.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            } else if !searching {
                Text("⌘F")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Theme.wellFill(for: scheme),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    searching ? accent.opacity(0.6) : Theme.subtleSeparator(for: scheme),
                    lineWidth: searching ? 1.15 : 0.75
                )
        )
        .frame(width: 224)
    }

    private var searchPlaceholder: String {
        switch monitor.section {
        case .cpu, .memory: "搜索进程名或 PID"
        case .storage: "搜索目录、分类或文件名"
        case .network: "搜索联网应用名或 PID"
        }
    }

    private func footerSummary(rows: [ProcessRow]) -> String {
        switch monitor.section {
        case .cpu, .memory:
            return "\(rows.count) 个进程"
        case .storage:
            if storage.mode == .largeFiles {
                return "\(storage.largeFiles.count) 个大文件（≥ 50 MB）"
            }
            return "\(storage.currentItems.count) 项存储统计"
        case .network:
            let count = networkMonitor?.filtered(query: monitor.query).count ?? 0
            return "\(count) 个联网应用"
        }
    }

    private func footerTimestamp(snapshot: Snapshot) -> Date? {
        switch monitor.section {
        case .cpu, .memory: snapshot.timestamp
        case .storage: storage.lastScannedAt ?? snapshot.timestamp
        case .network: networkMonitor?.updatedAt ?? snapshot.timestamp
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
        }
        if monitor.mainVisible && monitor.section == .network {
            networkMonitor?.start()
        } else {
            networkMonitor?.stop()
        }
    }
}

private struct SidebarMetricRow: View {
    let section: DashboardSection
    let selected: Bool
    let snapshot: Snapshot
    let status: StatusReading
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let info = metricStyle
        let sectionAccent = info.gradient.start
        let downColor = Theme.downloadColor(for: scheme)
        let upColor = Theme.uploadColor(for: scheme)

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
                    Text(primaryReadout)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(selected || info.alert ? sectionAccent : .primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if section == .network {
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
        case .storage:
            return snapshot.disk.map { "\(Int(($0.ratio * 100).rounded()))%" } ?? "—"
        case .network:
            guard let speed = status.speed else { return "—" }
            return NetworkSpeed.format(speed.upload + speed.download)
        }
    }

    private var secondaryReadout: String {
        switch section {
        case .cpu:
            return "近 60 秒负载"
        case .memory:
            return snapshot.memory.map { "\($0.used.memorySize) / \($0.total.memorySize)" } ?? "读取中"
        case .storage:
            return snapshot.disk.map { "剩 \($0.remaining.compactDiskSize) / \($0.total.compactDiskSize)" }
                ?? "读取中"
        case .network:
            return ""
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
        case .storage:
            let level = Resource.disk.loadLevel(snapshot)
            return (
                Resource.disk.fraction(snapshot), Theme.metricGradient(.disk, level: level, scheme: scheme),
                level != .normal
            )
        case .network:
            let net = Theme.networkAccent(for: scheme)
            return (nil, GradientPair(start: net, end: Theme.downloadColor(for: scheme)), false)
        }
    }
}
