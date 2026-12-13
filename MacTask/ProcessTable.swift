import SwiftUI

@MainActor
func appIcon(_ id: ProcessID) -> NSImage? {
    struct Icons {
        @MainActor static let cache: NSCache<NSString, NSImage> = {
            let cache = NSCache<NSString, NSImage>()
            cache.countLimit = 128
            return cache
        }()
    }
    let key = "\(id.pid)-\(id.start)" as NSString
    if let icon = Icons.cache.object(forKey: key) { return icon }
    let icon =
        NSRunningApplication(processIdentifier: id.pid)?.icon
        ?? NSImage(systemSymbolName: "gearshape", accessibilityDescription: "后台进程")
    if let icon { Icons.cache.setObject(icon, forKey: key) }
    return icon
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
        let table = NSTableView()
        table.style = .inset
        table.rowHeight = 28
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        for key in Column.allCases {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            column.title = key.rawValue
            column.minWidth = key == .name ? 180 : 90
            column.width = key == .name ? 360 : 128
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
            let text: String
            switch column {
            case .name:
                text = entry.name
                let icon = appIcon(entry.id)
                if cell.imageView?.image !== icon { cell.imageView?.image = icon }
            case .cpu: text = entry.cpu.map(percent) ?? "—"
            case .memory: text = entry.memory?.memorySize ?? "—"
            case .pid: text = String(entry.id.pid)
            }
            if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
        }

        private func makeCell(_ column: Column) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = NSUserInterfaceItemIdentifier(column.rawValue)
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(label)
            cell.textField = label
            if column == .name {
                let icon = NSImageView()
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 18),
                    icon.heightAnchor.constraint(equalToConstant: 18),
                    label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
                ])
            } else {
                label.alignment = .right
                label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            ])
            return cell
        }
    }
}
