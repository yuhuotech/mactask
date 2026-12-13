import SwiftUI

enum Resource: String, CaseIterable {
    case cpu = "CPU"
    case memory = "内存"
    case disk = "启动盘"

    var color: Color {
        switch self {
        case .cpu: .blue
        case .memory: .purple
        case .disk: .teal
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        }
    }

    func fraction(_ snapshot: Snapshot) -> Double? {
        switch self {
        case .cpu: snapshot.cpu.map { $0 / 100 }
        case .memory: snapshot.memory?.ratio
        case .disk: snapshot.disk?.ratio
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
}

struct ResourceCard: View {
    let resource: Resource
    let monitor: Monitor

    var body: some View {
        let snapshot = monitor.snapshot
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: resource.symbol).foregroundStyle(resource.color)
                Text(resource.rawValue).fontWeight(.medium).fixedSize()
                Spacer(minLength: 0)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Text(resource.value(snapshot, compact: false))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            if resource == .cpu {
                trend.frame(height: 28)
            } else {
                Meter(value: resource.fraction(snapshot), color: resource.color)
                    .frame(height: 28)
            }
        }
        .resourceCardStyle()
    }

    private var detail: String {
        let snapshot = monitor.snapshot
        switch resource {
        case .cpu: return "近 60 秒"
        case .memory: return snapshot.memory.map { "已用 \(percent($0.ratio * 100))" } ?? ""
        case .disk: return snapshot.disk.map { "可用 \($0.remaining.diskSize)" } ?? ""
        }
    }

    private var trend: some View {
        let points = monitor.history
        return Canvas { context, size in
            guard let end = points.last?.date, points.count > 1 else { return }
            let positions = points.map { point in
                CGPoint(
                    x: size.width * (1 + point.date.timeIntervalSince(end) / 60),
                    y: size.height * (1 - point.value / 100))
            }
            var path = Path()
            path.addLines(positions)
            context.stroke(path, with: .color(.blue), lineWidth: 1.6)
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.addLine(to: CGPoint(x: positions[0].x, y: size.height))
            path.closeSubpath()
            context.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: [.blue.opacity(0.4), .blue.opacity(0.04)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        }
        .background(alignment: .bottom) { Divider() }
    }
}

extension View {
    func resourceCardStyle() -> some View {
        self.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.quaternary, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

struct Meter: View {
    let value: Double?
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    if let value {
                        Capsule().fill(color.gradient).frame(width: proxy.size.width * value)
                    }
                }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
