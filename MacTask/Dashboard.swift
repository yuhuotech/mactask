import SwiftUI

struct Dashboard: View {
    @Bindable var monitor: Monitor
    let updater: Updater
    @Environment(\.openWindow) private var openWindow
    @FocusState private var searching: Bool

    var body: some View {
        let snapshot = monitor.snapshot
        let rows = snapshot.filtered(query: monitor.query, order: monitor.order)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    monitor.order = ProcessOrder()
                } label: {
                    ResourceCard(resource: .cpu, monitor: monitor)
                }
                .help("按 CPU 占用降序排列")
                Button {
                    monitor.order = ProcessOrder(column: .memory)
                } label: {
                    ResourceCard(resource: .memory, monitor: monitor)
                }
                .help("按内存占用降序排列，已用量为估算值")
                ResourceCard(resource: .disk, monitor: monitor)
                NetworkRates(monitor: monitor, compact: false)
                    .resourceCardStyle()
            }
            .fixedSize(horizontal: false, vertical: true)
            .buttonStyle(.plain)
            .padding(16)
            Divider()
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
            Divider()
            HStack(spacing: 10) {
                Text("\(rows.count) 个进程")
                if let notice = monitor.notice {
                    Button {
                        monitor.notice = nil
                    } label: {
                        Label(notice, systemImage: "xmark.circle")
                    }.buttonStyle(.plain)
                }
                Spacer()
                if !snapshot.warnings.isEmpty {
                    let warnings = snapshot.warnings.joined(separator: " · ")
                    Label(warnings, systemImage: "info.circle").lineLimit(1).help(warnings)
                }
                if let time = snapshot.timestamp {
                    Text("更新于 \(time.formatted(date: .omitted, time: .standard))")
                        .monospacedDigit()
                }
                Text("·").foregroundStyle(.tertiary)
                UpdateFooterControl(updater: updater)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 9)
        }
        .frame(minWidth: 700, minHeight: 420)
        .background(.bar)
        .toolbar {
            ToolbarItem {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索进程名或 PID", text: $monitor.query)
                        .textFieldStyle(.plain).focused($searching)
                        .onExitCommand {
                            monitor.query = ""
                            searching = false
                        }
                    if !monitor.query.isEmpty {
                        Button {
                            monitor.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .frame(width: 220)
            }
        }
        .background {
            Button("搜索进程") { searching = true }
                .keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .onAppear {
            monitor.openMainWindow = { openWindow(id: "main") }
        }
    }
}
