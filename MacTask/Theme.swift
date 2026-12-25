import AppKit
import SwiftUI

enum LoadLevel: Equatable, Sendable {
    case normal
    case elevated
    case critical

    var label: String {
        switch self {
        case .normal: "状态正常"
        case .elevated: "负载偏高"
        case .critical: "负载过高"
        }
    }

    static func forRatio(_ ratio: Double?, resource: Resource = .cpu) -> LoadLevel {
        guard let ratio else { return .normal }
        switch resource {
        case .disk:
            if ratio >= 0.95 { return .critical }
            if ratio >= 0.90 { return .elevated }
            return .normal
        case .cpu, .memory:
            if ratio >= 0.90 { return .critical }
            if ratio >= 0.75 { return .elevated }
            return .normal
        }
    }

    static func forProcessCPU(_ cpu: Double?) -> LoadLevel {
        guard let cpu else { return .normal }
        if cpu >= 80 { return .critical }
        if cpu >= 35 { return .elevated }
        return .normal
    }

    static func forProcessEnergy(_ watts: Double?) -> LoadLevel {
        guard let watts else { return .normal }
        if watts >= 4.0 { return .critical }
        if watts >= 1.2 { return .elevated }
        return .normal
    }

    static func forProcessEnergy1h(_ joules: Double?) -> LoadLevel {
        guard let joules else { return .normal }
        if joules >= 3_600 { return .critical }
        if joules >= 720 { return .elevated }
        return .normal
    }

    static func forProcessEnergyCycle(_ joules: Double?, activeSeconds: TimeInterval) -> LoadLevel {
        guard let joules else { return .normal }
        let scale = max(1.0, min(6.0, activeSeconds / 3_600.0))
        if joules >= 3_600 * scale { return .critical }
        if joules >= 720 * scale { return .elevated }
        return .normal
    }
}

struct GradientPair: Equatable, Sendable {
    let start: Color
    let end: Color

    var linear: LinearGradient {
        LinearGradient(colors: [start, end], startPoint: .leading, endPoint: .trailing)
    }

    var ring: LinearGradient {
        LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

enum Theme {
    // 校准后的指标主色与渐变色板，避开刺眼的默认原色并兼顾浅色/深色可读性。
    static func metricGradient(_ resource: Resource, level: LoadLevel = .normal, scheme: ColorScheme)
        -> GradientPair
    {
        let dark = scheme == .dark
        switch level {
        case .critical:
            return dark
                ? GradientPair(start: Color(hex: 0xF87171), end: Color(hex: 0xFB7185))
                : GradientPair(start: Color(hex: 0xE5484D), end: Color(hex: 0xF43F5E))
        case .elevated:
            return dark
                ? GradientPair(start: Color(hex: 0xFBBF24), end: Color(hex: 0xFB923C))
                : GradientPair(start: Color(hex: 0xE5900B), end: Color(hex: 0xF97316))
        case .normal:
            switch resource {
            case .cpu:
                return dark
                    ? GradientPair(start: Color(hex: 0x4F9CF9), end: Color(hex: 0x7DC4FF))
                    : GradientPair(start: Color(hex: 0x2574F4), end: Color(hex: 0x529BFF))
            case .memory:
                return dark
                    ? GradientPair(start: Color(hex: 0x9B82FF), end: Color(hex: 0xC4A8FF))
                    : GradientPair(start: Color(hex: 0x7357F6), end: Color(hex: 0x9D84FF))
            case .disk:
                return dark
                    ? GradientPair(start: Color(hex: 0x2DD4BF), end: Color(hex: 0x5EEAD4))
                    : GradientPair(start: Color(hex: 0x0E9F8F), end: Color(hex: 0x2FC5B3))
            }
        }
    }

    static func metricAccent(_ resource: Resource, level: LoadLevel = .normal, scheme: ColorScheme) -> Color {
        metricGradient(resource, level: level, scheme: scheme).start
    }

    static func uploadColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0xFB923C) : Color(hex: 0xEA6A2C)
    }

    static func downloadColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x38BDF8) : Color(hex: 0x0284C7)
    }

    static func networkAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x60A5FA) : Color(hex: 0x3B82F6)
    }

    static func energyGradient(level: LoadLevel = .normal, scheme: ColorScheme) -> GradientPair {
        let dark = scheme == .dark
        switch level {
        case .critical:
            return dark
                ? GradientPair(start: Color(hex: 0xF87171), end: Color(hex: 0xFB7185))
                : GradientPair(start: Color(hex: 0xE5484D), end: Color(hex: 0xF43F5E))
        case .elevated:
            return dark
                ? GradientPair(start: Color(hex: 0xFBBF24), end: Color(hex: 0xFB923C))
                : GradientPair(start: Color(hex: 0xE5900B), end: Color(hex: 0xF97316))
        case .normal:
            return dark
                ? GradientPair(start: Color(hex: 0x34D399), end: Color(hex: 0x6EE7B7))
                : GradientPair(start: Color(hex: 0x10B981), end: Color(hex: 0x34D399))
        }
    }

    static func energyAccent(level: LoadLevel = .normal, scheme: ColorScheme) -> Color {
        energyGradient(level: level, scheme: scheme).start
    }

    static func watchdogAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x818CF8) : Color(hex: 0x4F46E5)
    }

    static func statusGood(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x10B981)
    }

    static func windowCanvas(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x15171C) : Color(hex: 0xF3F5F8)
    }

    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x1E2128) : Color(hex: 0xFFFFFF)
    }

    static func popoverCardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.92)
    }

    static func wellFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.038)
    }

    static func hoverFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.05)
    }

    static func sidebarSelectionFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.88)
    }

    static func sidebarSelectionStroke(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.07)
    }

    static func trackFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.085)
    }

    static func cardStroke(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.095) : Color.black.opacity(0.075)
    }

    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.05)
    }

    static func subtleSeparator(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065)
    }

    static func processCPUAccent(for cpu: Double?, scheme: ColorScheme) -> Color? {
        guard let cpu, cpu >= 5 else { return nil }
        switch LoadLevel.forProcessCPU(cpu) {
        case .critical: return scheme == .dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
        case .elevated: return scheme == .dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
        case .normal: return scheme == .dark ? Color(hex: 0x60A5FA) : Color(hex: 0x2563EB)
        }
    }

    // 供 AppKit NSTableView 复用的进程 CPU 热度色，保持与下拉面板一致。
    static func processCPUNSColor(for cpu: Double?) -> NSColor? {
        guard let cpu, cpu >= 5 else { return nil }
        switch LoadLevel.forProcessCPU(cpu) {
        case .critical: return NSColor.systemRed
        case .elevated: return NSColor.systemOrange
        case .normal: return NSColor.systemBlue
        }
    }

    static func processEnergyAccent(for watts: Double?, scheme: ColorScheme) -> Color? {
        guard let watts, watts >= 0.05 else { return nil }
        switch LoadLevel.forProcessEnergy(watts) {
        case .critical: return scheme == .dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
        case .elevated: return scheme == .dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
        case .normal: return scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x059669)
        }
    }

    static func processEnergyNSColor(for watts: Double?) -> NSColor? {
        guard let watts, watts >= 0.05 else { return nil }
        switch LoadLevel.forProcessEnergy(watts) {
        case .critical: return NSColor.systemRed
        case .elevated: return NSColor.systemOrange
        case .normal: return NSColor.systemGreen
        }
    }

    static func processEnergy1hAccent(for joules: Double?, scheme: ColorScheme) -> Color? {
        guard let joules, joules >= 36 else { return nil }
        switch LoadLevel.forProcessEnergy1h(joules) {
        case .critical: return scheme == .dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
        case .elevated: return scheme == .dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
        case .normal: return scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x059669)
        }
    }

    static func processEnergy1hNSColor(for joules: Double?) -> NSColor? {
        guard let joules, joules >= 36 else { return nil }
        switch LoadLevel.forProcessEnergy1h(joules) {
        case .critical: return NSColor.systemRed
        case .elevated: return NSColor.systemOrange
        case .normal: return NSColor.systemGreen
        }
    }

    static func processEnergyCycleAccent(
        for joules: Double?,
        activeSeconds: TimeInterval,
        scheme: ColorScheme
    ) -> Color? {
        let scale = max(1.0, min(6.0, activeSeconds / 3_600.0))
        guard let joules, joules >= 36 * scale else { return nil }
        switch LoadLevel.forProcessEnergyCycle(joules, activeSeconds: activeSeconds) {
        case .critical: return scheme == .dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
        case .elevated: return scheme == .dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
        case .normal: return scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x059669)
        }
    }

    static func processEnergyCycleNSColor(for joules: Double?, activeSeconds: TimeInterval) -> NSColor? {
        let scale = max(1.0, min(6.0, activeSeconds / 3_600.0))
        guard let joules, joules >= 36 * scale else { return nil }
        switch LoadLevel.forProcessEnergyCycle(joules, activeSeconds: activeSeconds) {
        case .critical: return NSColor.systemRed
        case .elevated: return NSColor.systemOrange
        case .normal: return NSColor.systemGreen
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

enum SparklineMath {
    // 将近 60 秒采样点映射到画布坐标，保留水平和垂直内边距避免曲线和终点光晕贴边裁切。
    static func points(
        from history: [CPUPoint], in size: CGSize, window: TimeInterval = 60,
        insetX: CGFloat = 6, insetY: CGFloat = 5
    ) -> [CGPoint] {
        guard let end = history.last?.date, history.count > 1,
            size.width > insetX * 2, size.height > insetY * 2
        else {
            return []
        }
        let usableWidth = size.width - insetX * 2
        let usableHeight = size.height - insetY * 2
        return history.map { point in
            let xRatio = max(0, min(1, 1 + point.date.timeIntervalSince(end) / window))
            let yRatio = max(0, min(1, point.value / 100))
            return CGPoint(
                x: insetX + usableWidth * xRatio,
                y: insetY + usableHeight * (1 - yRatio)
            )
        }
    }

    static func scaledPoints(
        from history: [CPUPoint], in size: CGSize, maxValue: Double, window: TimeInterval = 60,
        insetX: CGFloat = 6, insetY: CGFloat = 5
    ) -> [CGPoint] {
        guard let end = history.last?.date, history.count > 1,
            maxValue > 0, size.width > insetX * 2, size.height > insetY * 2
        else {
            return []
        }
        let usableWidth = size.width - insetX * 2
        let usableHeight = size.height - insetY * 2
        return history.map { point in
            let xRatio = max(0, min(1, 1 + point.date.timeIntervalSince(end) / window))
            let yRatio = max(0, min(1, point.value / maxValue))
            return CGPoint(
                x: insetX + usableWidth * xRatio,
                y: insetY + usableHeight * (1 - yRatio)
            )
        }
    }

    // 使用中点二次贝塞尔平滑折线，避免生硬尖角，同时保证不超出采样值包络。
    static func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for index in 1..<points.count - 1 {
            let current = points[index]
            let next = points[index + 1]
            let mid = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
            path.addQuadCurve(to: mid, control: current)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }
}
