#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// MacTask 低饱和度原生 macOS AppIcon 矢量生成器（零第三方依赖）
// 用法：
//   swift scripts/generate-icon.swift [slate|frost|mist]          # 直接生成 MacTask/AppIcon.icns
//   swift scripts/generate-icon.swift preview [输出目录]          # 导出全部 3 套预览 PNG 与对比图

struct IconPalette {
    let id: String
    let label: String
    let bgTop: CGColor
    let bgBottom: CGColor
    let innerBorderTop: CGColor
    let innerBorderBottom: CGColor
    let trackColor: CGColor
    let ringStart: CGColor
    let ringEnd: CGColor
    let pulseColor: CGColor
    let pulseShadow: CGColor
    let bgGlow: CGColor
}

func rgba(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: CGColorSpaceCreateDeviceRGB(),
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255,
            CGFloat((hex >> 8) & 0xFF) / 255,
            CGFloat(hex & 0xFF) / 255,
            alpha,
        ]
    )!
}

let palettes: [IconPalette] = [
    IconPalette(
        id: "slate",
        label: "方案 1 · 钛灰深空岩",
        bgTop: rgba(0x323842),
        bgBottom: rgba(0x1C2028),
        innerBorderTop: rgba(0xFFFFFF, 0.16),
        innerBorderBottom: rgba(0xFFFFFF, 0.03),
        trackColor: rgba(0xFFFFFF, 0.09),
        ringStart: rgba(0x88B0DC),
        ringEnd: rgba(0x5B86B8),
        pulseColor: rgba(0xF0F4F8),
        pulseShadow: rgba(0x000000, 0.34),
        bgGlow: rgba(0x88B0DC, 0.12)
    ),
    IconPalette(
        id: "frost",
        label: "方案 2 · 霜白瓷感",
        bgTop: rgba(0xFFFFFF),
        bgBottom: rgba(0xE8EDF3),
        innerBorderTop: rgba(0xFFFFFF, 0.95),
        innerBorderBottom: rgba(0x000000, 0.08),
        trackColor: rgba(0x1E293B, 0.085),
        ringStart: rgba(0x6D96C7),
        ringEnd: rgba(0x4770A3),
        pulseColor: rgba(0x283241),
        pulseShadow: rgba(0x1E293B, 0.12),
        bgGlow: rgba(0xFFFFFF, 0.22)
    ),
    IconPalette(
        id: "mist",
        label: "方案 3 · 雾霭莫兰迪蓝灰",
        bgTop: rgba(0x41536B),
        bgBottom: rgba(0x273548),
        innerBorderTop: rgba(0xFFFFFF, 0.20),
        innerBorderBottom: rgba(0xFFFFFF, 0.04),
        trackColor: rgba(0xFFFFFF, 0.12),
        ringStart: rgba(0xB8D0E8),
        ringEnd: rgba(0x88ABC9),
        pulseColor: rgba(0xF6F8FB),
        pulseShadow: rgba(0x0F172A, 0.30),
        bgGlow: rgba(0xA6C4E0, 0.14)
    ),
]

func drawIcon(palette: IconPalette, size: Int) -> CGImage {
    let scale = CGFloat(size) / 1024.0
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: scale, y: scale)

    // macOS 标准 1024×1024 图标安全区域：四周 100pt 留白，主圆角矩形 824×824，圆角 185pt
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 185
    let squircle = NSBezierPath(roundedRect: tileRect, xRadius: cornerRadius, yRadius: cornerRadius).cgPath

    // 柔和环境投影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: rgba(0x000000, 0.24))
    ctx.addPath(squircle)
    ctx.setFillColor(palette.bgBottom)
    ctx.fillPath()
    ctx.restoreGState()

    // 主背景渐变与顶部柔光
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: cs, colors: [palette.bgTop, palette.bgBottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    let glowGrad = CGGradient(
        colorsSpace: cs, colors: [palette.bgGlow, rgba(0x000000, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: CGPoint(x: 512, y: 780), startRadius: 20,
        endCenter: CGPoint(x: 512, y: 720), endRadius: 520,
        options: []
    )

    // 细腻内高光描边
    ctx.saveGState()
    let rimRect = tileRect.insetBy(dx: 4, dy: 4)
    let rimPath = NSBezierPath(roundedRect: rimRect, xRadius: cornerRadius - 4, yRadius: cornerRadius - 4).cgPath
    ctx.addPath(rimPath)
    ctx.setLineWidth(8)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: cs,
        colors: [palette.innerBorderTop, palette.innerBorderBottom] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(rimGrad, start: CGPoint(x: 512, y: 920), end: CGPoint(x: 512, y: 104), options: [])
    ctx.restoreGState()

    // 环形仪表底轨与 78% 进度弧
    let center = CGPoint(x: 512, y: 512)
    let ringRadius: CGFloat = 264
    let ringWidth: CGFloat = 42

    ctx.saveGState()
    ctx.setStrokeColor(palette.trackColor)
    ctx.setLineWidth(ringWidth)
    ctx.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    let startAngle: CGFloat = .pi / 2
    let endAngle: CGFloat = startAngle - (.pi * 2 * 0.78)
    ctx.saveGState()
    let arcPath = CGMutablePath()
    arcPath.addArc(center: center, radius: ringRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    let strokedArc = arcPath.copy(
        strokingWithWidth: ringWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.addPath(strokedArc)
    ctx.clip()
    let ringGrad = CGGradient(
        colorsSpace: cs, colors: [palette.ringStart, palette.ringEnd] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        ringGrad, start: CGPoint(x: 240, y: 780), end: CGPoint(x: 784, y: 244), options: [])
    ctx.restoreGState()

    // 视觉居中 M 形脉冲波形
    let pulse = CGMutablePath()
    pulse.move(to: CGPoint(x: 336, y: 484))
    pulse.addLine(to: CGPoint(x: 388, y: 484))
    pulse.addLine(to: CGPoint(x: 445, y: 616))
    pulse.addLine(to: CGPoint(x: 512, y: 386))
    pulse.addLine(to: CGPoint(x: 579, y: 616))
    pulse.addLine(to: CGPoint(x: 636, y: 484))
    pulse.addLine(to: CGPoint(x: 688, y: 484))

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: palette.pulseShadow)
    ctx.setStrokeColor(palette.pulseColor)
    ctx.setLineWidth(40)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(pulse)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()
    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to path: String) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GenerateIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法编码 PNG"])
    }
    try data.write(to: URL(fileURLWithPath: path))
}

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let command = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "slate"

if command == "preview" {
    let outDir =
        CommandLine.arguments.count > 2
        ? CommandLine.arguments[2]
        : repoRoot.appendingPathComponent("docs/icons").path
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

    var rendered: [(IconPalette, CGImage)] = []
    for (idx, p) in palettes.enumerated() {
        let img = drawIcon(palette: p, size: 512)
        try savePNG(img, to: "\(outDir)/icon-\(idx + 1)-\(p.id).png")
        rendered.append((p, img))
    }

    let width = 1140
    let height = 430
    let cs = CGColorSpaceCreateDeviceRGB()
    let sheet = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    sheet.setFillColor(rgba(0xECEFF3))
    sheet.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let dockRect = CGRect(x: 44, y: 78, width: width - 88, height: 306)
    let dockPath = NSBezierPath(roundedRect: dockRect, xRadius: 48, yRadius: 48).cgPath
    sheet.addPath(dockPath)
    sheet.setFillColor(rgba(0xFFFFFF, 0.62))
    sheet.fillPath()
    sheet.addPath(dockPath)
    sheet.setStrokeColor(rgba(0x000000, 0.08))
    sheet.setLineWidth(1.5)
    sheet.strokePath()

    let nsCtx = NSGraphicsContext(cgContext: sheet, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    for (idx, item) in rendered.enumerated() {
        let x = CGFloat(100 + idx * 330)
        sheet.draw(item.1, in: CGRect(x: x, y: 92, width: 280, height: 280))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor(srgbRed: 0.18, green: 0.21, blue: 0.26, alpha: 1),
        ]
        let str = NSAttributedString(string: item.0.label, attributes: attrs)
        let strSize = str.size()
        str.draw(at: NSPoint(x: x + (280 - strSize.width) / 2, y: 28))
    }
    NSGraphicsContext.restoreGraphicsState()
    try savePNG(sheet.makeImage()!, to: "\(outDir)/icon-candidates.png")
    print("Exported icon previews to \(outDir)")
} else {
    guard let chosen = palettes.first(where: { $0.id == command }) else {
        fputs("Usage: swift scripts/generate-icon.swift [slate|frost|mist|preview]\n", stderr)
        exit(1)
    }
    let fm = FileManager.default
    let stage = fm.temporaryDirectory.appendingPathComponent("mactask-icon-\(UUID().uuidString)")
    let iconsetDir = stage.appendingPathComponent("AppIcon.iconset")
    defer { try? fm.removeItem(at: stage) }
    try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

    let specs: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for (filename, px) in specs {
        try savePNG(drawIcon(palette: chosen, size: px), to: iconsetDir.appendingPathComponent(filename).path)
    }

    let outputICNS = repoRoot.appendingPathComponent("MacTask/AppIcon.icns").path
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS]
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else {
        fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
        exit(proc.terminationStatus)
    }
    print("Generated \(outputICNS) using palette '\(chosen.id)' (\(chosen.label))")
}
