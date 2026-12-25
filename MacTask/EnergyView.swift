import AppKit
import SwiftUI

struct EnergyMenuCard: View {
    let reading: SystemEnergyReading?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let level = reading?.loadLevel ?? .normal
        let accent = Theme.energyAccent(level: level, scheme: scheme)
        let secondary = secondaryRow(reading: reading, accent: accent)

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                IconBadge(symbol: "bolt.fill", accent: accent, size: 20, iconSize: 10)
                Text("实时能耗")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if reading?.isLowPowerModeEnabled == true {
                    Text("低电")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(scheme == .dark ? 0.18 : 0.12), in: Capsule())
                } else if let battery = reading?.battery {
                    Text("\(battery.levelPercent)%")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(battery.levelPercent <= 20 ? Color.orange : .secondary)
                }
            }

            if let reading, reading.hasAnyPowerData {
                VStack(spacing: 5) {
                    compactRow(
                        label: "整机",
                        symbol: "bolt.fill",
                        color: accent,
                        value: reading.systemPowerWatts.map(EnergyFormat.systemWatts) ?? "—"
                    )
                    compactRow(
                        label: secondary.label,
                        symbol: secondary.symbol,
                        color: secondary.color,
                        value: secondary.value
                    )
                }
            } else {
                VStack(spacing: 5) {
                    compactRow(
                        label: "整机",
                        symbol: "bolt.slash",
                        color: .secondary,
                        value: reading == nil ? "采集中" : "不支持"
                    )
                    compactRow(
                        label: "状态",
                        symbol: "thermometer.medium",
                        color: reading?.thermalState.isElevated == true ? .orange : accent,
                        value: reading?.thermalState.label ?? "—"
                    )
                }
            }
        }
    }

    private func secondaryRow(reading: SystemEnergyReading?, accent: Color) -> (
        label: String, symbol: String, color: Color, value: String
    ) {
        guard let reading else {
            return ("状态", "thermometer.medium", .secondary, "—")
        }
        if let battery = reading.battery {
            if battery.externalConnected, let inputW = reading.adapterInputWatts {
                return (
                    "输入",
                    "powerplug.fill",
                    Theme.metricAccent(.cpu, scheme: scheme),
                    EnergyFormat.systemWatts(inputW)
                )
            }
            if !battery.externalConnected {
                let mins = battery.displayRemainingMinutes
                return (
                    "续航",
                    battery.levelPercent <= 20 ? "battery.25" : "battery.75",
                    battery.levelPercent <= 20 ? .orange : accent,
                    mins.map(EnergyFormat.durationMinutes) ?? "估算中"
                )
            }
            return (
                "电源",
                battery.externalConnected ? "powerplug.fill" : "battery.75",
                accent,
                battery.statusText
            )
        }
        return (
            "热状态",
            "thermometer.medium",
            reading.thermalState.isElevated ? .orange : accent,
            reading.thermalState.label
        )
    }

    private func compactRow(label: String, symbol: String, color: Color, value: String) -> some View {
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

struct EnergyTable: NSViewRepresentable {
    let monitor: Monitor
    let rows: [ProcessRow]
    let selection: ProcessID?
    let reveal: ProcessID?
    let order: EnergyOrder
    var cycleSummary: EnergyCycleSummary? = nil
    var actions: ProcessRowActions? = nil

    func makeCoordinator() -> Coordinator { Coordinator(monitor: monitor, actions: actions) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let table = NSTableView()
        table.style = .inset
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        for key in EnergyColumn.allCases {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            column.title = key.rawValue
            switch key {
            case .name:
                column.minWidth = 136
                column.width = 206
            case .cycle:
                column.minWidth = 84
                column.width = 94
            case .energy1h:
                column.minWidth = 76
                column.width = 84
            case .energy:
                column.minWidth = 72
                column.width = 80
            case .wakeups:
                column.minWidth = 68
                column.width = 78
            case .cpu:
                column.minWidth = 60
                column.width = 70
            case .pid:
                column.minWidth = 52
                column.width = 60
            }
            column.headerCell.alignment = key == .name ? .left : .right
            column.sortDescriptorPrototype = NSSortDescriptor(
                key: key.rawValue, ascending: key == .name || key == .pid)
            if key == .cycle {
                column.headerToolTip =
                    cycleSummary?.columnTooltip
                    ?? "本轮动态能耗：电池模式统计拔电以来，插电模式按等效满电消耗动态自适应（2h~10h），默认按此排序"
            }
            if key == .energy1h {
                column.headerToolTip = "过去 1 小时滑动窗口内内核 PMU 累计计算能耗（mWh / Wh）"
            }
            if key == .energy {
                column.headerToolTip = "当前采样周期内内核 PMU 记账的进程瞬时计算功耗（mW / W）"
            }
            if key == .wakeups {
                column.headerToolTip = "每秒从空闲态唤醒 CPU 封装的次数，频繁唤醒会显著增加待机耗电"
            }
            table.addTableColumn(column)
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        context.coordinator.attachMenu(to: table)
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        coordinator.actions = actions
        coordinator.cycleActiveSeconds = cycleSummary?.activeSeconds ?? 0
        coordinator.updating = true
        defer { coordinator.updating = false }
        if let cycleColumn = table.tableColumn(
            withIdentifier: NSUserInterfaceItemIdentifier(EnergyColumn.cycle.rawValue))
        {
            let nextTooltip =
                cycleSummary?.columnTooltip
                ?? "本轮动态能耗：电池模式统计拔电以来，插电模式按等效满电消耗动态自适应（2h~10h），默认按此排序"
            if cycleColumn.headerToolTip != nextTooltip {
                cycleColumn.headerToolTip = nextTooltip
            }
        }
        if table.sortDescriptors.first?.key != order.column.rawValue
            || table.sortDescriptors.first?.ascending != order.ascending
        {
            table.sortDescriptors = [NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending)]
        }
        let oldCount = coordinator.rows.count
        coordinator.rows = rows
        if oldCount != rows.count { table.noteNumberOfRowsChanged() }
        table.enumerateAvailableRowViews { _, row in
            guard rows.indices.contains(row) else { return }
            for (index, column) in table.tableColumns.enumerated() {
                guard let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? NSTableCellView,
                    let key = EnergyColumn(rawValue: column.identifier.rawValue)
                else { continue }
                coordinator.configure(cell, column: key, entry: rows[row])
            }
        }
        if let selection, let index = rows.firstIndex(where: { $0.id == selection }) {
            if table.selectedRow != index {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            if reveal == selection {
                table.scrollRowToVisible(index)
                DispatchQueue.main.async {
                    if monitor.reveal == selection { monitor.reveal = nil }
                }
            }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let monitor: Monitor
        var actions: ProcessRowActions? {
            didSet { menuDelegate.actions = actions }
        }
        var rows: [ProcessRow] = []
        var cycleActiveSeconds: TimeInterval = 0
        var updating = false
        private let menuDelegate = ProcessTableMenuDelegate()

        init(monitor: Monitor, actions: ProcessRowActions?) {
            self.monitor = monitor
            self.actions = actions
            super.init()
            menuDelegate.actions = actions
            menuDelegate.rowsProvider = { [weak self] in self?.rows ?? [] }
        }

        func attachMenu(to table: NSTableView) {
            menuDelegate.attach(to: table)
        }

        @objc func handleDoubleClick(_ sender: NSTableView) {
            let rowIndex = sender.clickedRow
            guard rowIndex >= 0, rows.indices.contains(rowIndex) else { return }
            actions?.onOpenApp(rows[rowIndex], nil)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard !updating, let descriptor = tableView.sortDescriptors.first,
                let key = descriptor.key, let column = EnergyColumn(rawValue: key)
            else { return }
            monitor.energyOrder = EnergyOrder(column: column, ascending: descriptor.ascending)
            tableView.scrollToBeginningOfDocument(nil)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            monitor.selection = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
            monitor.notice = nil
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let identifier = tableColumn?.identifier,
                let column = EnergyColumn(rawValue: identifier.rawValue)
            else { return nil }
            let cell =
                tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
                ?? makeCell(column)
            configure(cell, column: column, entry: rows[row])
            return cell
        }

        func configure(_ cell: NSTableCellView, column: EnergyColumn, entry: ProcessRow) {
            switch column {
            case .name:
                if cell.textField?.stringValue != entry.name { cell.textField?.stringValue = entry.name }
                let icon = appIcon(entry.id)
                if cell.imageView?.image !== icon { cell.imageView?.image = icon }
            case .cycle:
                let text = entry.energyCycleJoules.map(EnergyFormat.wattHours(fromJoules:)) ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
                if let badge = cell as? EnergyBadgeCellView {
                    badge.applyHeat(
                        color: Theme.processEnergyCycleNSColor(
                            for: entry.energyCycleJoules, activeSeconds: cycleActiveSeconds))
                }
            case .energy1h:
                let text = entry.energy1hJoules.map(EnergyFormat.wattHours(fromJoules:)) ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
                let color = Theme.processEnergy1hNSColor(for: entry.energy1hJoules)
                cell.textField?.textColor = color ?? .secondaryLabelColor
                cell.textField?.font = .monospacedDigitSystemFont(
                    ofSize: 12, weight: color != nil ? .medium : .regular)
            case .energy:
                let text = entry.energyWatts.map(EnergyFormat.processWatts) ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
                let color = Theme.processEnergyNSColor(for: entry.energyWatts)
                cell.textField?.textColor = color ?? .secondaryLabelColor
                cell.textField?.font = .monospacedDigitSystemFont(
                    ofSize: 12, weight: color != nil ? .medium : .regular)
            case .wakeups:
                let text = entry.idleWakeupsPerSecond.map(EnergyFormat.wakeupsPerSecond) ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
                let high = (entry.idleWakeupsPerSecond ?? 0) >= 50
                cell.textField?.textColor = high ? .systemOrange : .secondaryLabelColor
                cell.textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: high ? .medium : .regular)
            case .cpu:
                let text = entry.cpu.map(percent) ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
            case .pid:
                let text = String(entry.id.pid)
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
            }
        }

        private func makeCell(_ column: EnergyColumn) -> NSTableCellView {
            if column == .cycle {
                return EnergyBadgeCellView(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            }
            let cell = NSTableCellView()
            cell.identifier = NSUserInterfaceItemIdentifier(column.rawValue)
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(label)
            cell.textField = label
            switch column {
            case .name:
                label.font = .systemFont(ofSize: 13, weight: .medium)
                label.textColor = .labelColor
                let icon = NSImageView()
                icon.translatesAutoresizingMaskIntoConstraints = false
                icon.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(icon)
                cell.imageView = icon
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 20),
                    icon.heightAnchor.constraint(equalToConstant: 20),
                    label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                ])
            case .energy1h, .energy, .wakeups, .cpu:
                label.alignment = .right
                label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                label.textColor = .secondaryLabelColor
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
            case .pid:
                label.alignment = .right
                label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
                label.textColor = .tertiaryLabelColor
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
            case .cycle:
                break
            }
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            ])
            return cell
        }
    }
}

private final class EnergyBadgeCellView: NSTableCellView {
    private let pill = NSView()
    private var currentTint: NSColor?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 6
        pill.layer?.cornerCurve = .continuous
        addSubview(pill)

        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabelColor
        pill.addSubview(label)
        textField = label

        NSLayoutConstraint.activate([
            pill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.heightAnchor.constraint(equalToConstant: 22),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not implemented") }

    func applyHeat(color tint: NSColor?) {
        if tint === currentTint { return }
        currentTint = tint
        updateColors()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let emphasized = backgroundStyle == .emphasized
        if let tint = currentTint {
            textField?.textColor = emphasized ? .white : tint
            textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                pill.layer?.backgroundColor =
                    (emphasized ? NSColor.white.withAlphaComponent(0.22) : tint.withAlphaComponent(0.14)).cgColor
            }
        } else {
            textField?.textColor = emphasized ? .white : .secondaryLabelColor
            textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            pill.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
