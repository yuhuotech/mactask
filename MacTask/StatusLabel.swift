import SwiftUI

struct StatusReading: Sendable {
    var cpu: Double?
    var speed: NetworkSpeed?
    var networkError: String?

    var cpuText: String {
        guard let cpu else { return "–" }
        return String(format: "%02d", Int(cpu.rounded()))
    }
    var upload: String { speed.map { NetworkSpeed.format($0.upload) } ?? "—" }
    var download: String { speed.map { NetworkSpeed.format($0.download) } ?? "—" }

    // 单张模板图让系统在浅色、深色和高亮状态下自动着色。
    func menuImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 87, height: 22), flipped: false) { _ in
            func draw(_ text: String, centeredAt x: CGFloat, y: CGFloat, size: CGFloat) {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                    .foregroundColor: NSColor.black,
                ]
                let bounds = text.size(withAttributes: attributes)
                text.draw(
                    at: NSPoint(x: x - bounds.width / 2, y: y - bounds.height / 2), withAttributes: attributes)
            }

            let ring = NSRect(x: 1, y: 1, width: 20, height: 20)
            let track = NSBezierPath(ovalIn: ring)
            track.lineWidth = 1.6
            NSColor.black.withAlphaComponent(0.30).setStroke()
            track.stroke()
            if let cpu, cpu > 0 {
                let arc = NSBezierPath()
                arc.appendArc(
                    withCenter: NSPoint(x: 11, y: 11), radius: 10,
                    startAngle: 90, endAngle: 90 - cpu * 3.6, clockwise: true)
                arc.lineWidth = 1.8
                arc.lineCapStyle = .round
                NSColor.black.setStroke()
                arc.stroke()
            }
            draw(cpuText, centeredAt: 11, y: 11, size: cpuText.count == 3 ? 7.6 : 10)
            NSColor.black.withAlphaComponent(0.45).setFill()
            NSRect(x: 26, y: 3, width: 1, height: 16).fill()
            for (up, y, text) in [(true, CGFloat(16.5), upload), (false, CGFloat(5.5), download)] {
                let sign: CGFloat = up ? 1 : -1
                let arrow = NSBezierPath()
                arrow.lineCapStyle = .round
                arrow.lineJoinStyle = .round
                arrow.lineWidth = 1.4
                arrow.move(to: NSPoint(x: 34, y: y - 3.3 * sign))
                arrow.line(to: NSPoint(x: 34, y: y + 3.3 * sign))
                arrow.move(to: NSPoint(x: 31.4, y: y + 0.7 * sign))
                arrow.line(to: NSPoint(x: 34, y: y + 3.3 * sign))
                arrow.line(to: NSPoint(x: 36.6, y: y + 0.7 * sign))
                NSColor.black.setStroke()
                arrow.stroke()
                draw(text, centeredAt: 62, y: y, size: 8.75)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct NetworkRates: View {
    let monitor: Monitor
    let compact: Bool

    var body: some View {
        let status = monitor.status
        let layout = compact ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 9))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "network").foregroundStyle(.indigo)
                Text("实时网速").fontWeight(.medium)
            }
            if let error = status.networkError {
                Label("网速不可用", systemImage: "exclamationmark.triangle").help(error)
            } else {
                layout {
                    rate("上行", symbol: "arrow.up", color: .orange, value: status.upload)
                    rate("下行", symbol: "arrow.down", color: .blue, value: status.download)
                }
            }
        }
    }

    private func rate(_ title: String, symbol: String, color: Color, value: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color).fontWeight(.semibold)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: compact ? 14 : 17, weight: .semibold, design: .rounded))
                .monospacedDigit().minimumScaleFactor(0.75)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
