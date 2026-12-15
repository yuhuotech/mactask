import CoreText
import SwiftUI

struct StatusReading: Sendable {
    static let menuImageSize = NSSize(width: 68, height: 22)

    struct DisplayKey: Equatable, Sendable {
        let cpuRounded: Int?
        let upload: String
        let download: String
        let networkError: String?
    }

    var cpu: Double?
    var speed: NetworkSpeed?
    var networkError: String?

    var cpuRounded: Int? { cpu.map { Int($0.rounded()) } }

    var cpuText: String {
        guard let rounded = cpuRounded else { return "–" }
        return String(format: "%02d", rounded)
    }
    var upload: String { speed.map { NetworkSpeed.format($0.upload) } ?? "—" }
    var download: String { speed.map { NetworkSpeed.format($0.download) } ?? "—" }

    var displayKey: DisplayKey {
        DisplayKey(cpuRounded: cpuRounded, upload: upload, download: download, networkError: networkError)
    }

    var accessibilityLabel: String {
        "MacTask，CPU \(cpuText)，上行 \(upload)，下行 \(download)"
    }

    // 预渲染为预乘 Alpha 模板位图，避免 AppKit 重绘与副屏 Replicant 截屏时反复执行绘制闭包和 UIFoundation 排版。
    func menuImage(scale: CGFloat = 2) -> NSImage {
        let clampedScale = max(1, min(3, scale.rounded()))
        let width = Int(Self.menuImageSize.width * clampedScale)
        let height = Int(Self.menuImageSize.height * clampedScale)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: TextCache.colorSpace, bitmapInfo: bitmapInfo
            )
        else {
            let empty = NSImage(size: Self.menuImageSize)
            empty.isTemplate = true
            return empty
        }
        context.scaleBy(x: clampedScale, y: clampedScale)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(false)
        context.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)

        // 圆环底轨（直径 15.5 pt，与系统原生及常规菜单栏图标高度齐平）
        context.setAlpha(0.28)
        context.setLineWidth(1.35)
        context.strokeEllipse(in: CGRect(x: 1.75, y: 3.25, width: 15.5, height: 15.5))

        // CPU 进度弧
        if let rounded = cpuRounded, rounded > 0 {
            let fraction = min(100, Double(rounded)) / 100
            let start = CGFloat.pi / 2
            let end = start - CGFloat(fraction) * 2 * .pi
            context.setAlpha(1.0)
            context.setLineWidth(1.55)
            context.setLineCap(.round)
            context.addArc(
                center: CGPoint(x: 9.5, y: 11), radius: 7.75, startAngle: start, endAngle: end, clockwise: true)
            context.strokePath()
        }

        // 圆环内 CPU 数字
        context.setAlpha(1.0)
        Self.drawText(
            cpuText, x: 9.5, centerY: 11, align: .center, style: cpuText.count == 3 ? .compactCPU : .normalCPU,
            in: context)

        // 细竖向分隔线
        context.setAlpha(0.38)
        context.fill(CGRect(x: 21.25, y: 4, width: 0.75, height: 14))

        // 上行与下行细箭头及紧贴左对齐速率（整体收在 16 pt 高度内，与常规菜单栏监控样式一致）
        context.setAlpha(1.0)
        context.setLineWidth(1.15)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (up, y, text) in [(true, CGFloat(15.2), upload), (false, CGFloat(6.8), download)] {
            let sign: CGFloat = up ? 1 : -1
            context.move(to: CGPoint(x: 26.5, y: y - 2.4 * sign))
            context.addLine(to: CGPoint(x: 26.5, y: y + 2.4 * sign))
            context.move(to: CGPoint(x: 24.5, y: y + 0.4 * sign))
            context.addLine(to: CGPoint(x: 26.5, y: y + 2.4 * sign))
            context.addLine(to: CGPoint(x: 28.5, y: y + 0.4 * sign))
            context.strokePath()
            Self.drawText(text, x: 31.0, centerY: y, align: .left, style: .speed, in: context)
        }

        guard let cgImage = context.makeImage() else {
            let empty = NSImage(size: Self.menuImageSize)
            empty.isTemplate = true
            return empty
        }
        let image = NSImage(cgImage: cgImage, size: Self.menuImageSize)
        image.isTemplate = true
        return image
    }

    private enum TextStyle {
        case compactCPU, normalCPU, speed

        var spec: TextSpec {
            switch self {
            case .compactCPU: TextCache.compactCPU
            case .normalCPU: TextCache.normalCPU
            case .speed: TextCache.speed
            }
        }
    }

    private struct TextSpec: @unchecked Sendable {
        let attributes: CFDictionary
        let capHeight: CGFloat
    }

    private enum TextCache {
        static let colorSpace = CGColorSpaceCreateDeviceRGB()
        static let compactCPU = makeSpec(size: 6.4, weight: .semibold)
        static let normalCPU = makeSpec(size: 8.2, weight: .semibold)
        static let speed = makeSpec(size: 8.0, weight: .semibold)

        private static func makeSpec(size: CGFloat, weight: NSFont.Weight) -> TextSpec {
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            let ctFont = font as CTFont
            let attributes =
                [kCTFontAttributeName: ctFont, kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any]
                as CFDictionary
            return TextSpec(attributes: attributes, capHeight: CTFontGetCapHeight(ctFont))
        }
    }

    private enum TextAlignment {
        case left, center
    }

    private static func drawText(
        _ text: String, x: CGFloat, centerY: CGFloat, align: TextAlignment, style: TextStyle, in context: CGContext
    ) {
        let spec = style.spec
        let attributed = CFAttributedStringCreate(nil, text as CFString, spec.attributes)!
        let line = CTLineCreateWithAttributedString(attributed)
        let originX: CGFloat
        if align == .center {
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            originX = x - width / 2
        } else {
            originX = x
        }
        // 用大写字母高度（capHeight）视觉居中，数字在圆环和箭头旁更对齐。
        let origin = CGPoint(x: originX, y: centerY - spec.capHeight / 2)
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
    }
}

struct NetworkRates: View {
    let monitor: Monitor
    let compact: Bool
    var isActive: Bool = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let status = monitor.status
        let upColor = Theme.uploadColor(for: scheme)
        let downColor = Theme.downloadColor(for: scheme)
        let netAccent = Theme.networkAccent(for: scheme)

        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(spacing: 7) {
                IconBadge(
                    symbol: "arrow.up.arrow.down",
                    accent: netAccent,
                    size: compact ? 20 : 24,
                    iconSize: compact ? 10 : 11.5
                )
                Text("实时网速")
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if isActive && !compact {
                    MetricPillBadge(text: "当前视图", accent: netAccent)
                } else if status.networkError == nil {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(
                                (status.speed.map { $0.upload + $0.download > 0 } == true)
                                    ? Theme.statusGood(for: scheme)
                                    : Color.secondary.opacity(0.45)
                            )
                            .frame(width: 5.5, height: 5.5)
                        Text(status.speed == nil ? "采集中" : "在线")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let error = status.networkError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("网速不可用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, compact ? 4 : 10)
                .help(error)
            } else if compact {
                HStack(spacing: 8) {
                    compactPod(title: "上行", symbol: "arrow.up", color: upColor, value: status.upload)
                    compactPod(title: "下行", symbol: "arrow.down", color: downColor, value: status.download)
                }
            } else {
                VStack(spacing: 7) {
                    dashboardPod(title: "上行", symbol: "arrow.up", color: upColor, value: status.upload)
                    dashboardPod(title: "下行", symbol: "arrow.down", color: downColor, value: status.download)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private func compactPod(title: String, symbol: String, color: Color, value: String) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(color.opacity(scheme == .dark ? 0.2 : 0.13))
                .frame(width: 22, height: 22)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(color)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    private func dashboardPod(title: String, symbol: String, color: Color, value: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color.opacity(scheme == .dark ? 0.22 : 0.13))
                .frame(width: 20, height: 20)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(color)
                }
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(Theme.wellFill(for: scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.subtleSeparator(for: scheme), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}
