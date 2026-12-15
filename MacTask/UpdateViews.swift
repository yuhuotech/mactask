import SwiftUI

struct UpdateBanner: View {
    let updater: Updater
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = Theme.metricAccent(.cpu, scheme: scheme)
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            statusRow {
                ProgressView().controlSize(.small)
                Text("正在检查更新…").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        case .upToDate(let version):
            statusRow {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.statusGood(for: scheme))
                Text("已是最新版本 v\(version)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        case .available(let manifest, let sourceName):
            HStack(spacing: 9) {
                IconBadge(symbol: "arrow.down.circle.fill", accent: accent, size: 24, iconSize: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text("发现新版本 v\(manifest.version)")
                        .font(.system(size: 12, weight: .semibold))
                    Text("通过\(sourceName)获取")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("更新并重启") {
                    Task { await updater.installAvailableUpdate() }
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(accent.gradient, in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(
                accent.opacity(scheme == .dark ? 0.16 : 0.09),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(accent.opacity(0.28), lineWidth: 0.5)
            )
        case .downloading(let manifest, let progress, let sourceName):
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("通过\(sourceName)下载 v\(manifest.version)")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                Meter(value: progress, gradient: Theme.metricGradient(.cpu, scheme: scheme), height: 6)
            }
            .padding(10)
            .background(
                Theme.popoverCardFill(for: scheme),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Theme.cardStroke(for: scheme), lineWidth: 0.5)
            )
        case .verifying(let manifest):
            statusRow {
                ProgressView().controlSize(.small)
                Text("正在校验 v\(manifest.version) 签名与完整性…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        case .installing(let manifest):
            statusRow {
                ProgressView().controlSize(.small)
                Text("正在安装 v\(manifest.version) 并自动重启…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(message)
                Spacer(minLength: 4)
                Button("重试") {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(scheme == .dark ? 0.2 : 0.12), in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(
                Color.orange.opacity(scheme == .dark ? 0.14 : 0.08),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.5)
            )
        }
    }

    private func statusRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 7) {
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            Theme.wellFill(for: scheme),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
    }
}

struct UpdateFooterControl: View {
    let updater: Updater
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = Theme.metricAccent(.cpu, scheme: scheme)
        switch updater.state {
        case .idle:
            Button {
                Task { await updater.checkForUpdates(userInitiated: true) }
            } label: {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("检查更新中…")
            }
        case .upToDate(let version):
            Button {
                Task { await updater.checkForUpdates(userInitiated: true) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.statusGood(for: scheme))
                    Text("v\(version) 已最新")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        case .available(let manifest, let sourceName):
            Button {
                Task { await updater.installAvailableUpdate() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle.fill")
                    Text("更新至 v\(manifest.version)")
                        .fontWeight(.semibold)
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(accent.opacity(scheme == .dark ? 0.2 : 0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("通过\(sourceName)下载并自动替换重启")
        case .downloading(let manifest, let progress, let sourceName):
            Text("下载 v\(manifest.version) \(Int((progress * 100).rounded()))% · \(sourceName)")
                .monospacedDigit()
                .foregroundStyle(accent)
        case .verifying:
            Text("正在校验签名…").foregroundStyle(accent)
        case .installing:
            Text("正在重启更新…").foregroundStyle(accent)
        case .failed(let message):
            Button {
                Task { await updater.checkForUpdates(userInitiated: true) }
            } label: {
                Label("更新失败，点此重试", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            .help(message)
        }
    }
}
