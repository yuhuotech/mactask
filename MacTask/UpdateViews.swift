import SwiftUI

struct UpdateBanner: View {
    let updater: Updater

    var body: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在检查更新…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 4)
        case .upToDate(let version):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
                Text("已是最新版本 v\(version)").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 4)
        case .available(let manifest, let sourceName):
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发现新版本 v\(manifest.version)").font(.caption.weight(.semibold))
                    Text("通过\(sourceName)获取").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("更新并重启") {
                    Task { await updater.installAvailableUpdate() }
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(8)
            .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        case .downloading(let manifest, let progress, let sourceName):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("正在通过\(sourceName)下载 v\(manifest.version)…").font(.caption).lineLimit(1)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%").font(.caption).monospacedDigit().foregroundStyle(
                        .secondary)
                }
                ProgressView(value: progress).progressViewStyle(.linear)
            }
            .padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        case .verifying(let manifest):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在校验 v\(manifest.version) 签名与完整性…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 4)
        case .installing(let manifest):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在安装 v\(manifest.version) 并自动重启…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 4)
        case .failed(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(message)
                Spacer()
                Button("重试") {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .controlSize(.small)
            }
            .padding(8)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct UpdateFooterControl: View {
    let updater: Updater

    var body: some View {
        switch updater.state {
        case .idle:
            Button("检查更新") {
                Task { await updater.checkForUpdates(userInitiated: true) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("检查更新中…")
            }
        case .upToDate(let version):
            Button("v\(version) 已最新") {
                Task { await updater.checkForUpdates(userInitiated: true) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        case .available(let manifest, let sourceName):
            Button {
                Task { await updater.installAvailableUpdate() }
            } label: {
                Label("更新至 v\(manifest.version) 并重启", systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
            .help("通过\(sourceName)下载并自动替换重启")
        case .downloading(let manifest, let progress, let sourceName):
            Text("下载 v\(manifest.version) \(Int((progress * 100).rounded()))% · \(sourceName)")
                .monospacedDigit()
                .foregroundStyle(.blue)
        case .verifying:
            Text("正在校验签名…").foregroundStyle(.blue)
        case .installing:
            Text("正在重启更新…").foregroundStyle(.blue)
        case .failed(let message):
            Button {
                Task { await updater.checkForUpdates(userInitiated: true) }
            } label: {
                Label("更新失败，点此重试", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            .help(message)
        }
    }
}
