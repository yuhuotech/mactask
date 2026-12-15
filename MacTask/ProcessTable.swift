import SwiftUI

@MainActor
func appIcon(_ id: ProcessID) -> NSImage? {
    struct Icons {
        @MainActor static let cache: NSCache<NSString, NSImage> = {
            let cache = NSCache<NSString, NSImage>()
            cache.countLimit = 128
            return cache
        }()

        @MainActor static let fallback: NSImage = {
            let size = NSSize(width: 20, height: 20)
            let image = NSImage(size: size, flipped: false) { rect in
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
                NSColor.secondaryLabelColor.withAlphaComponent(0.13).setFill()
                path.fill()
                NSColor.secondaryLabelColor.withAlphaComponent(0.22).setStroke()
                path.lineWidth = 0.6
                path.stroke()
                if let symbol = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: "后台进程")?
                    .withSymbolConfiguration(
                        NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
                    )
                {
                    let drawSize = symbol.size
                    let origin = NSPoint(
                        x: (rect.width - drawSize.width) / 2,
                        y: (rect.height - drawSize.height) / 2
                    )
                    symbol.draw(
                        in: NSRect(origin: origin, size: drawSize), from: .zero, operation: .sourceOver,
                        fraction: 0.75)
                }
                return true
            }
            image.isTemplate = true
            return image
        }()
    }
    let key = "\(id.pid)-\(id.start)" as NSString
    if let icon = Icons.cache.object(forKey: key) { return icon }
    let icon = NSRunningApplication(processIdentifier: id.pid)?.icon ?? Icons.fallback
    Icons.cache.setObject(icon, forKey: key)
    return icon
}

@MainActor
func appIcon(pid: Int32, processID: ProcessID?) -> NSImage? {
    if let processID { return appIcon(processID) }
    return appIcon(ProcessID(pid: pid, start: 0))
}

struct ProcessTable: NSViewRepresentable {
    let monitor: Monitor
    let rows: [ProcessRow]
    let selection: ProcessID?
    let reveal: ProcessID?
    let order: ProcessOrder

    func makeCoordinator() -> Coordinator { Coordinator(monitor: monitor) }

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
        for key in Column.allCases {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            column.title = key.rawValue
            switch key {
            case .name:
                column.minWidth = 180
                column.width = 320
            case .cpu:
                column.minWidth = 82
                column.width = 96
            case .memory:
                column.minWidth = 86
                column.width = 104
            case .pid:
                column.minWidth = 64
                column.width = 76
            }
            column.headerCell.alignment = key == .name ? .left : .right
            column.sortDescriptorPrototype = NSSortDescriptor(
                key: key.rawValue, ascending: key == .name || key == .pid)
            if key == .cpu { column.headerToolTip = "单个逻辑核心满载为 100%，多线程进程可以超过 100%" }
            if key == .memory { column.headerToolTip = "进程实际内存占用（physical footprint）" }
            table.addTableColumn(column)
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        coordinator.updating = true
        defer { coordinator.updating = false }
        if table.sortDescriptors.first?.key != order.column.rawValue
            || table.sortDescriptors.first?.ascending != order.ascending
        {
            table.sortDescriptors = [NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending)]
        }
        let oldCount = coordinator.rows.count
        coordinator.rows = rows
        if oldCount != rows.count { table.noteNumberOfRowsChanged() }
        // 保留已有行视图和滚动位置，屏幕外的行会在首次显示时取最新数据。
        table.enumerateAvailableRowViews { _, row in
            guard rows.indices.contains(row) else { return }
            for (index, column) in table.tableColumns.enumerated() {
                guard let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? NSTableCellView,
                    let key = Column(rawValue: column.identifier.rawValue)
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
        var rows: [ProcessRow] = []
        var updating = false

        init(monitor: Monitor) { self.monitor = monitor }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard !updating, let descriptor = tableView.sortDescriptors.first,
                let key = descriptor.key, let column = Column(rawValue: key)
            else { return }
            monitor.order = ProcessOrder(column: column, ascending: descriptor.ascending)
            tableView.scrollToBeginningOfDocument(nil)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            monitor.selection = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
            monitor.notice = nil
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let identifier = tableColumn?.identifier,
                let column = Column(rawValue: identifier.rawValue)
            else { return nil }
            let cell =
                tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
                ?? makeCell(column)
            configure(cell, column: column, entry: rows[row])
            return cell
        }

        func configure(_ cell: NSTableCellView, column: Column, entry: ProcessRow) {
            switch column {
            case .name:
                if cell.textField?.stringValue != entry.name { cell.textField?.stringValue = entry.name }
                let icon = appIcon(entry.id)
                if cell.imageView?.image !== icon { cell.imageView?.image = icon }
            case .cpu:
                let text = entry.cpu.map(percent) ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
                if let badge = cell as? CPUBadgeCellView {
                    badge.applyHeat(for: entry.cpu)
                }
            case .memory:
                let text = entry.memory?.memorySize ?? "—"
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
                let heavy = (entry.memory ?? 0) >= 512 * 1_048_576
                cell.textField?.textColor = heavy ? .labelColor : .secondaryLabelColor
                cell.textField?.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: heavy ? .medium : .regular)
            case .pid:
                let text = String(entry.id.pid)
                if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
            }
        }

        private func makeCell(_ column: Column) -> NSTableCellView {
            if column == .cpu {
                return CPUBadgeCellView(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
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
            case .memory:
                label.alignment = .right
                label.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
                label.textColor = .secondaryLabelColor
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
            case .pid:
                label.alignment = .right
                label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
                label.textColor = .tertiaryLabelColor
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
            case .cpu:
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

private final class CPUBadgeCellView: NSTableCellView {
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

    func applyHeat(for cpu: Double?) {
        let tint = Theme.processCPUNSColor(for: cpu)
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
