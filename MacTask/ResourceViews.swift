import SwiftUI

enum Resource: String, CaseIterable {
    case cpu = "CPU"
    case memory = "内存"
    case disk = "存储"

    var color: Color {
        switch self {
        case .cpu: Color(hex: 0x2574F4)
        case .memory: Color(hex: 0x7357F6)
        case .disk: Color(hex: 0x0E9F8F)
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu.fill"
        case .memory: "memorychip.fill"
        case .disk: "internaldrive.fill"
        }
    }

    func fraction(_ snapshot: Snapshot) -> Double? {
        switch self {
        case .cpu: snapshot.cpu.map { min(1, max(0, $0 / 100)) }
        case .memory: snapshot.memory.map { min(1, max(0, $0.ratio)) }
        case .disk: snapshot.disk.map { min(1, max(0, $0.ratio)) }
        }
    }

    func loadLevel(_ snapshot: Snapshot) -> LoadLevel {
        LoadLevel.forRatio(fraction(snapshot), resource: self)
    }

    func primaryValue(_ snapshot: Snapshot) -> String {
        switch self {
        case .cpu:
            return snapshot.cpu.map { percent($0) } ?? (snapshot.warnings.contains("CPU 读取失败") ? "—" : "采集中")
        case .memory:
            return snapshot.memory?.used.memorySize ?? "—"
        case .disk:
            return snapshot.disk?.used.compactDiskSize ?? "—"
        }
    }

    func secondaryValue(_ snapshot: Snapshot) -> String? {
        switch self {
        case .cpu:
            return nil
        case .memory:
            return snapshot.memory.map { "/ \($0.total.memorySize)" }
        case .disk:
            return snapshot.disk.map { "/ \($0.total.compactDiskSize)" }
        }
    }

    func ringCenterText(_ snapshot: Snapshot) -> String {
        guard let value = fraction(snapshot) else { return "—" }
        return "\(Int((value * 100).rounded()))%"
    }

    func compactSubtitle(_ snapshot: Snapshot) -> String {
        switch self {
        case .cpu:
            return snapshot.cpu.map { percent($0) } ?? "采集中"
        case .memory:
            return snapshot.memory?.used.memorySize ?? "—"
        case .disk:
            return snapshot.disk.map { "剩 \($0.remaining.compactDiskSize)" } ?? "—"
        }
    }

    func value(_ snapshot: Snapshot, compact: Bool) -> String {
        switch self {
        case .cpu:
            return snapshot.cpu.map { percent($0) } ?? (snapshot.warnings.contains("CPU 读取失败") ? "—" : "采集中…")
        case .memory:
            guard let memory = snapshot.memory else { return "—" }
            return "\(memory.used.memorySize) / \(memory.total.memorySize)"
        case .disk:
            guard let disk = snapshot.disk else { return "—" }
            if compact { return "可用 \(disk.remaining.diskSize)" }
            return "\(disk.used.diskSize) / \(disk.total.diskSize)"
        }
    }
}

func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }

extension UInt64 {
    var memorySize: String {
        let mb = Double(self) / 1_048_576
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.1f GB", mb / 1024)
    }

    var diskSize: String {
        formatted(.byteCount(style: .decimal, allowedUnits: [.gb, .tb]))
    }

    // 主界面展示用的精简容量格式：避免 796.09 GB 这类过多小数造成视觉杂乱。
    var compactDiskSize: String {
        let gb = Double(self) / 1_000_000_000
        if gb >= 1000 {
            return String(format: "%.2f TB", gb / 1000).replacingOccurrences(of: ".00 TB", with: " TB")
        }
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        }
        if gb >= 1 {
            return String(format: "%.1f GB", gb)
        }
        return String(format: "%.0f MB", Double(self) / 1_000_000)
    }
}

struct IconBadge: View {
    let symbol: String
    let accent: Color
    var size: CGFloat = 24
    var iconSize: CGFloat = 12

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let radius = size * 0.29
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        accent.opacity(scheme == .dark ? 0.28 : 0.16),
                        accent.opacity(scheme == .dark ? 0.14 : 0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(accent.opacity(scheme == .dark ? 0.32 : 0.22), lineWidth: 0.5)
            )
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: size, height: size)
    }
}

struct MetricPillBadge: View {
    let text: String
    let accent: Color

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(accent)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(accent.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
    }
}

struct Meter: View {
    let value: Double?
    let gradient: GradientPair
    var height: CGFloat = 8
    var showTicks: Bool = false
    var shimmering: Bool = false
    var animated: Bool = false

    @Environment(\.colorScheme) private var scheme

    init(
        value: Double?, color: Color, height: CGFloat = 8, showTicks: Bool = false, shimmering: Bool = false,
        animated: Bool = false
    ) {
        self.value = value
        self.gradient = GradientPair(start: color, end: color.opacity(0.85))
        self.height = height
        self.showTicks = showTicks
        self.shimmering = shimmering
        self.animated = animated
    }

    init(
        value: Double?, gradient: GradientPair, height: CGFloat = 8, showTicks: Bool = false,
        shimmering: Bool = false, animated: Bool = false
    ) {
        self.value = value
        self.gradient = gradient
        self.height = height
        self.showTicks = showTicks
        self.shimmering = shimmering
        self.animated = animated
    }

    var body: some View {
        let clamped = value.map { min(1, max(0, $0)) }
        let quantized = clamped.map { ($0 * 100).rounded() / 100 }
        let isMini = height <= 4.5
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.trackFill(for: scheme))
                    .overlay(
                        Capsule().strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
                    )
                if showTicks {
                    HStack(spacing: 0) {
                        Spacer()
                        tickMark
                        Spacer()
                        tickMark
                        Spacer()
                        tickMark
                        Spacer()
                    }
                    .padding(.horizontal, 1)
                }
                if let quantized, quantized > 0 {
                    let fillWidth = max(height, proxy.size.width * quantized)
                    let clampedWidth = min(proxy.size.width, fillWidth)
                    if isMini {
                        Capsule()
                            .fill(gradient.linear)
                            .frame(width: clampedWidth)
                    } else {
                        Capsule()
                            .fill(gradient.linear)
                            .overlay(alignment: .top) {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [.white.opacity(scheme == .dark ? 0.22 : 0.38), .clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .padding(.horizontal, 1)
                                    .frame(height: max(2, height * 0.48))
                            }
                            .overlay {
                                if shimmering {
                                    MeterShimmerBand(width: clampedWidth)
                                        .clipShape(Capsule())
                                }
                            }
                            .shadow(color: gradient.start.opacity(scheme == .dark ? 0.35 : 0.25), radius: 3, y: 1)
                            .frame(width: clampedWidth)
                    }
                }
            }
            .animation(animated ? .easeOut(duration: 0.35) : nil, value: quantized)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private var tickMark: some View {
        Rectangle()
            .fill(Theme.subtleSeparator(for: scheme))
            .frame(width: 0.75, height: height * 0.55)
    }
}

private struct MeterShimmerBand: View {
    let width: CGFloat
    @State private var phase: CGFloat = -0.45

    var body: some View {
        let bandWidth = max(36, width * 0.42)
        LinearGradient(
            colors: [.clear, .white.opacity(0.65), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: bandWidth)
        .offset(x: phase * (width + bandWidth))
        .onAppear {
            withAnimation(.linear(duration: 1.05).repeatForever(autoreverses: false)) {
                phase = 1.05
            }
        }
    }
}

struct RingGauge: View {
    let value: Double?
    let centerText: String
    let gradient: GradientPair
    var diameter: CGFloat = 48
    var lineWidth: CGFloat = 5.2
    var animated: Bool = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let clamped = value.map { min(1, max(0, $0)) } ?? 0
        // 按整数百分比量化弧长，与中心数字对齐，避免内存/存储微小浮点抖动触发 PaintShapeLayer 重绘。
        let quantized = (clamped * 100).rounded() / 100
        ZStack {
            Circle()
                .stroke(Theme.trackFill(for: scheme), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: quantized)
                .stroke(gradient.ring, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(
                    color: gradient.start.opacity(quantized > 0.02 ? (scheme == .dark ? 0.36 : 0.22) : 0),
                    radius: 3.5, y: 1
                )
                .animation(animated ? .easeOut(duration: 0.28) : nil, value: quantized)
            Text(centerText)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: diameter, height: diameter)
    }
}

struct SmoothSparkline: View {
    let history: [CPUPoint]
    let gradient: GradientPair
    var maxValue: Double = 100

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.wellFill(for: scheme))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
                )
            Canvas { context, size in
                // 50% 参考虚线
                var midLine = Path()
                midLine.move(to: CGPoint(x: 4, y: size.height / 2))
                midLine.addLine(to: CGPoint(x: size.width - 4, y: size.height / 2))
                context.stroke(
                    midLine,
                    with: .color(Theme.subtleSeparator(for: scheme)),
                    style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])
                )

                let points =
                    maxValue == 100
                    ? SparklineMath.points(from: history, in: size, insetX: 6, insetY: 6)
                    : SparklineMath.scaledPoints(
                        from: history, in: size, maxValue: maxValue, insetX: 6, insetY: 6)
                guard points.count > 1, let first = points.first, let last = points.last else { return }
                let linePath = SparklineMath.smoothPath(through: points)

                var areaPath = linePath
                areaPath.addLine(to: CGPoint(x: last.x, y: size.height))
                areaPath.addLine(to: CGPoint(x: first.x, y: size.height))
                areaPath.closeSubpath()

                context.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [
                            gradient.start.opacity(scheme == .dark ? 0.34 : 0.24),
                            gradient.end.opacity(0.02),
                        ]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                context.stroke(
                    linePath,
                    with: .linearGradient(
                        Gradient(colors: [gradient.start, gradient.end]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: size.width, y: 0)
                    ),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )

                // 最新采样点柔光锚点
                let halo = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: halo), with: .color(gradient.start.opacity(0.24)))
                let dot = CGRect(x: last.x - 2.25, y: last.y - 2.25, width: 4.5, height: 4.5)
                context.fill(Path(ellipseIn: dot), with: .color(gradient.start))
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}
