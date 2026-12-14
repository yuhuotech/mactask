import SwiftUI

struct MenuPanel: View {
    let monitor: Monitor
    let updater: Updater
    let onOpenMain: () -> Void

    var body: some View {
        let snapshot = monitor.snapshot
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("MacTask").font(.headline)
                Text("v\(updater.currentVersion.description)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("检查更新") {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(updater.state.isBusy)
            }
            ForEach(Resource.allCases, id: \.self) { resource in
                VStack(spacing: 6) {
                    HStack {
                        Label(resource.rawValue, systemImage: resource.symbol)
                        Spacer()
                        Text(resource.value(snapshot, compact: true)).monospacedDigit()
                    }
                    Meter(value: resource.fraction(snapshot), color: resource.color)
                }
            }
            Divider()
            NetworkRates(monitor: monitor, compact: true)
            Divider()
            Text("CPU 占用最高").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            VStack(spacing: 2) {
                if let error = snapshot.processError {
                    Text(error)
                } else if snapshot.top.isEmpty {
                    Text(snapshot.cpu == nil ? "采集中…" : "暂无可读进程").foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.top) { row in
                        Button {
                            monitor.locate(row)
                            showMain()
                        } label: {
                            HStack {
                                if let icon = appIcon(row.id) {
                                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                                }
                                Text(row.name).lineLimit(1)
                                Spacer()
                                if let cpu = row.cpu { Text(percent(cpu)).monospacedDigit() }
                            }
                            .frame(height: 26).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("定位到 \(row.name) · PID \(row.id.pid)")
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
            if !snapshot.warnings.isEmpty {
                Text(snapshot.warnings.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let notice = monitor.notice {
                Text(notice)
                    .font(.caption).foregroundStyle(.secondary)
            }
            UpdateBanner(updater: updater)
            Divider()
            HStack {
                Button("打开主窗口", action: showMain)
                Spacer()
                Button("退出 MacTask") { NSApp.terminate(nil) }
            }
        }
        .padding(16).frame(width: 340)
    }

    private func showMain() {
        onOpenMain()
    }
}
