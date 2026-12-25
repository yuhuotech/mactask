import Darwin
import Foundation
import IOKit

enum EnergyThermalState: Int, Equatable, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    var label: String {
        switch self {
        case .nominal: "散热正常"
        case .fair: "轻度发热"
        case .serious: "散热偏高"
        case .critical: "严重过热"
        }
    }

    var isElevated: Bool {
        self == .serious || self == .critical
    }
}

enum PowerSourceKind: Equatable, Sendable {
    case smc
    case batteryTelemetry
    case batteryDischarge
    case unavailable

    var sourceLabel: String {
        switch self {
        case .smc: "SMC 硬件传感器"
        case .batteryTelemetry: "电源控制器遥测"
        case .batteryDischarge: "电池实时放电"
        case .unavailable: "硬件未提供功率传感"
        }
    }
}

struct BatteryRuntimeEstimate: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case systemWarmup
        case blending
        case steady

        var label: String {
            switch self {
            case .systemWarmup: "初始参考系统值"
            case .blending: "渐进融合中"
            case .steady: "稳态估算"
            }
        }
    }

    let minutes: Int
    let stage: Stage
    let activeDischargeSeconds: TimeInterval
    let smoothedWatts: Double?
    let systemMinutes: Int?

    var tooltipDetail: String {
        var parts: [String] = ["渐进续航 \(EnergyFormat.durationMinutes(minutes))（\(stage.label)"]
        if activeDischargeSeconds >= 60 {
            parts[0] += " · 已放电 \(Int((activeDischargeSeconds / 60).rounded())) 分钟"
        }
        if let watts = smoothedWatts {
            parts[0] += " · 平滑均耗 \(EnergyFormat.systemWatts(watts))"
        }
        parts[0] += "）"
        if let sys = systemMinutes, sys > 0 {
            parts.append("系统芯片原值 \(EnergyFormat.durationMinutes(sys))")
        }
        return parts.joined(separator: " ｜ ")
    }
}

struct BatteryTelemetry: Equatable, Sendable {
    let levelPercent: Int
    let isCharging: Bool
    let externalConnected: Bool
    let adapterWatts: Int?
    let adapterName: String?
    let systemPowerInWatts: Double?
    let batteryPowerWatts: Double?
    let systemLoadWatts: Double?
    let timeRemainingMinutes: Int?
    let cycleCount: Int?
    let healthPercent: Int?
    let rawCurrentCapacityMAh: Int?
    let nominalMaxCapacityMAh: Int?
    let voltageMV: Int?
    let estimatedRuntime: BatteryRuntimeEstimate?

    init(
        levelPercent: Int,
        isCharging: Bool,
        externalConnected: Bool,
        adapterWatts: Int?,
        adapterName: String?,
        systemPowerInWatts: Double?,
        batteryPowerWatts: Double?,
        systemLoadWatts: Double?,
        timeRemainingMinutes: Int?,
        cycleCount: Int?,
        healthPercent: Int?,
        rawCurrentCapacityMAh: Int? = nil,
        nominalMaxCapacityMAh: Int? = nil,
        voltageMV: Int? = nil,
        estimatedRuntime: BatteryRuntimeEstimate? = nil
    ) {
        self.levelPercent = levelPercent
        self.isCharging = isCharging
        self.externalConnected = externalConnected
        self.adapterWatts = adapterWatts
        self.adapterName = adapterName
        self.systemPowerInWatts = systemPowerInWatts
        self.batteryPowerWatts = batteryPowerWatts
        self.systemLoadWatts = systemLoadWatts
        self.timeRemainingMinutes = timeRemainingMinutes
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.rawCurrentCapacityMAh = rawCurrentCapacityMAh
        self.nominalMaxCapacityMAh = nominalMaxCapacityMAh
        self.voltageMV = voltageMV
        self.estimatedRuntime = estimatedRuntime
    }

    var remainingWattHours: Double? {
        guard let mah = rawCurrentCapacityMAh, let mv = voltageMV, mah > 0, mv > 0 else { return nil }
        return Double(mah) * Double(mv) / 1_000_000.0
    }

    var fullChargeWattHours: Double? {
        guard let maxMAh = nominalMaxCapacityMAh, let mv = voltageMV, maxMAh > 0, mv > 0 else { return nil }
        let wh = Double(maxMAh) * Double(mv) / 1_000_000.0
        return (15.0...250.0).contains(wh) ? wh : nil
    }

    var displayRemainingMinutes: Int? {
        if !externalConnected, let est = estimatedRuntime?.minutes, est > 0 {
            return est
        }
        return timeRemainingMinutes
    }

    func withEstimatedRuntime(_ estimate: BatteryRuntimeEstimate?) -> BatteryTelemetry {
        BatteryTelemetry(
            levelPercent: levelPercent,
            isCharging: isCharging,
            externalConnected: externalConnected,
            adapterWatts: adapterWatts,
            adapterName: adapterName,
            systemPowerInWatts: systemPowerInWatts,
            batteryPowerWatts: batteryPowerWatts,
            systemLoadWatts: systemLoadWatts,
            timeRemainingMinutes: timeRemainingMinutes,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            rawCurrentCapacityMAh: rawCurrentCapacityMAh,
            nominalMaxCapacityMAh: nominalMaxCapacityMAh,
            voltageMV: voltageMV,
            estimatedRuntime: estimate
        )
    }

    var statusText: String {
        if isCharging {
            return "充电中"
        }
        if externalConnected {
            return levelPercent >= 99 ? "已充满" : "电源供电"
        }
        return "电池供电"
    }

    var compactBadgeText: String {
        if !externalConnected, let mins = displayRemainingMinutes, mins > 0 {
            return "电池 \(levelPercent)% · 剩 \(EnergyFormat.durationMinutes(mins))"
        }
        if isCharging {
            return "充电中 · \(levelPercent)%"
        }
        if externalConnected {
            return "供电 · \(levelPercent)%"
        }
        return "电池 · \(levelPercent)%"
    }
}

struct SystemEnergyReading: Equatable, Sendable {
    let systemPowerWatts: Double?
    let powerSourceKind: PowerSourceKind
    let adapterInputWatts: Double?
    let battery: BatteryTelemetry?
    let thermalState: EnergyThermalState
    let isLowPowerModeEnabled: Bool

    var hasAnyPowerData: Bool {
        systemPowerWatts != nil || battery != nil
    }

    var loadLevel: LoadLevel {
        guard let watts = systemPowerWatts else {
            return thermalState.isElevated ? .elevated : .normal
        }
        if watts >= 45 || thermalState == .critical { return .critical }
        if watts >= 22 || thermalState == .serious { return .elevated }
        return .normal
    }

    func powerFraction(referenceWatts: Double = 60) -> Double? {
        guard let watts = systemPowerWatts, referenceWatts > 0 else { return nil }
        return min(1, max(0, watts / referenceWatts))
    }

    func withBattery(_ battery: BatteryTelemetry?) -> SystemEnergyReading {
        SystemEnergyReading(
            systemPowerWatts: systemPowerWatts,
            powerSourceKind: powerSourceKind,
            adapterInputWatts: adapterInputWatts,
            battery: battery,
            thermalState: thermalState,
            isLowPowerModeEnabled: isLowPowerModeEnabled
        )
    }

    static func compose(
        smcSystemWatts: Double?,
        smcAdapterWatts: Double?,
        battery: BatteryTelemetry?,
        thermalState: EnergyThermalState,
        isLowPowerModeEnabled: Bool
    ) -> SystemEnergyReading {
        let resolvedPower: Double?
        let kind: PowerSourceKind
        if let smc = smcSystemWatts, smc.isFinite, smc >= 0, smc < 500 {
            resolvedPower = smc
            kind = .smc
        } else if let load = battery?.systemLoadWatts, load.isFinite, load >= 0, load < 500 {
            resolvedPower = load
            kind = .batteryTelemetry
        } else if let bat = battery, !bat.externalConnected, let batW = bat.batteryPowerWatts, batW.isFinite {
            resolvedPower = abs(batW)
            kind = .batteryDischarge
        } else {
            resolvedPower = nil
            kind = .unavailable
        }

        let adapterInput: Double?
        if let fromBat = battery?.systemPowerInWatts, fromBat.isFinite, fromBat >= 0 {
            adapterInput = fromBat
        } else if let fromSMC = smcAdapterWatts, fromSMC.isFinite, fromSMC >= 0, fromSMC < 500 {
            adapterInput = fromSMC
        } else {
            adapterInput = nil
        }

        return SystemEnergyReading(
            systemPowerWatts: resolvedPower,
            powerSourceKind: kind,
            adapterInputWatts: adapterInput,
            battery: battery,
            thermalState: thermalState,
            isLowPowerModeEnabled: isLowPowerModeEnabled
        )
    }
}

struct EnergyPoint: Equatable, Sendable {
    let date: Date
    let watts: Double
}

enum EnergyFormat {
    static func systemWatts(_ watts: Double) -> String {
        guard watts.isFinite, watts >= 0 else { return "—" }
        if watts >= 100 {
            return String(format: "%.0f W", watts)
        }
        return String(format: "%.1f W", watts)
    }

    static func signedWatts(_ watts: Double) -> String {
        guard watts.isFinite else { return "—" }
        if abs(watts) < 0.05 { return "0.0 W" }
        let sign = watts > 0 ? "+" : "-"
        return "\(sign)\(String(format: "%.1f W", abs(watts)))"
    }

    static func processWatts(_ watts: Double) -> String {
        guard watts.isFinite, watts >= 0 else { return "—" }
        if watts >= 10 {
            return String(format: "%.1f W", watts)
        }
        if watts >= 1 {
            return String(format: "%.2f W", watts)
        }
        let mw = watts * 1_000
        if mw >= 10 {
            return String(format: "%.0f mW", mw)
        }
        if mw >= 1 {
            return String(format: "%.1f mW", mw)
        }
        if mw > 0 {
            return "< 1 mW"
        }
        return "0 mW"
    }

    static func joules(_ joules: Double) -> String {
        guard joules.isFinite, joules >= 0 else { return "—" }
        if joules >= 3_600 {
            return String(format: "%.2f Wh", joules / 3_600)
        }
        if joules >= 1_000 {
            return String(format: "%.1f kJ", joules / 1_000)
        }
        return String(format: "%.0f J", joules)
    }

    static func wattHours(fromJoules joules: Double) -> String {
        guard joules.isFinite, joules >= 0 else { return "—" }
        let wh = joules / 3_600.0
        if wh >= 10 {
            return String(format: "%.1f Wh", wh)
        }
        if wh >= 1 {
            return String(format: "%.2f Wh", wh)
        }
        let mwh = wh * 1_000.0
        if mwh >= 10 {
            return String(format: "%.0f mWh", mwh)
        }
        if mwh >= 1 {
            return String(format: "%.1f mWh", mwh)
        }
        if mwh >= 0.1 {
            return String(format: "%.1f mWh", mwh)
        }
        if mwh > 0 {
            return "< 0.1 mWh"
        }
        return "0 mWh"
    }

    static func windowDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3_570 { return "过去 1 小时" }
        if total < 60 { return "已采集 \(total) 秒" }
        let mins = total / 60
        return "已采集 \(mins) 分钟"
    }

    static func shortDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "<1m" }
        let totalMinutes = total / 60
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }

    static func wakeupsPerSecond(_ rate: Double) -> String {
        guard rate.isFinite, rate >= 0 else { return "—" }
        if rate >= 1000 {
            return String(format: "%.1fk /s", rate / 1000)
        }
        if rate >= 10 {
            return String(format: "%.0f /s", rate)
        }
        if rate >= 0.1 {
            return String(format: "%.1f /s", rate)
        }
        return "0 /s"
    }

    static func durationMinutes(_ minutes: Int) -> String {
        guard minutes > 0 else { return "—" }
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }
}

protocol SystemEnergyReadingProvider: Sendable {
    func read() -> SystemEnergyReading
    func readBatteryOnly() -> BatteryTelemetry?
}

extension SystemEnergyReadingProvider {
    func readBatteryOnly() -> BatteryTelemetry? {
        read().battery
    }
}

enum SMCValueDecoder {
    static func fourCC(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    static func decodeWatts(dataType: UInt32, dataSize: UInt32, bytes: [UInt8]) -> Double? {
        let fltType = fourCC("flt ")
        let sp78Type = fourCC("sp78")
        let fpe2Type = fourCC("fpe2")
        if dataType == fltType, dataSize == 4, bytes.count >= 4 {
            let bits =
                UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        }
        if dataType == sp78Type, dataSize == 2, bytes.count >= 2 {
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        }
        if dataType == fpe2Type, dataSize == 2, bytes.count >= 2 {
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        }
        return nil
    }
}

// 精确对齐 AppleSMC 内核驱动的 80 字节 SMCKeyData_t 结构。
private struct SMCKeyDataPacket {
    var key: UInt32 = 0
    var versMajor: UInt8 = 0
    var versMinor: UInt8 = 0
    var versBuild: UInt8 = 0
    var versReserved: UInt8 = 0
    var versRelease: UInt16 = 0
    var pad0: UInt16 = 0
    var pLimitVersion: UInt16 = 0
    var pLimitLength: UInt16 = 0
    var pLimitCPU: UInt32 = 0
    var pLimitGPU: UInt32 = 0
    var pLimitMem: UInt32 = 0
    var keyDataSize: UInt32 = 0
    var keyDataType: UInt32 = 0
    var keyDataAttributes: UInt8 = 0
    var pad1: UInt8 = 0
    var pad2: UInt8 = 0
    var pad3: UInt8 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var pad4: UInt8 = 0
    var data32: UInt32 = 0
    var bytes:
        (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
}

enum AppleSMCReader {
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let kKernelIndexSMC: UInt32 = 2

    static func readPowerKeys() -> (systemWatts: Double?, adapterWatts: Double?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return (nil, nil) }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else {
            return (nil, nil)
        }
        defer { IOServiceClose(conn) }

        let systemWatts = readWatts(conn: conn, key: "PSTR")
        let adapterWatts = readWatts(conn: conn, key: "PDTR")
        return (systemWatts, adapterWatts)
    }

    private static func readWatts(conn: io_connect_t, key: String) -> Double? {
        let packetSize = MemoryLayout<SMCKeyDataPacket>.size
        var input = SMCKeyDataPacket()
        var infoOut = SMCKeyDataPacket()
        input.key = SMCValueDecoder.fourCC(key)
        input.data8 = kSMCGetKeyInfo
        var infoSize = packetSize
        let kr1 = IOConnectCallStructMethod(conn, kKernelIndexSMC, &input, packetSize, &infoOut, &infoSize)
        guard kr1 == KERN_SUCCESS, infoOut.result == 0, infoOut.keyDataSize > 0, infoOut.keyDataSize <= 32 else {
            return nil
        }

        input.keyDataSize = infoOut.keyDataSize
        input.data8 = kSMCReadKey
        var readOut = SMCKeyDataPacket()
        var readSize = packetSize
        let kr2 = IOConnectCallStructMethod(conn, kKernelIndexSMC, &input, packetSize, &readOut, &readSize)
        guard kr2 == KERN_SUCCESS, readOut.result == 0 else { return nil }

        let rawBytes = withUnsafeBytes(of: &readOut.bytes) { Array($0.prefix(Int(infoOut.keyDataSize))) }
        return SMCValueDecoder.decodeWatts(
            dataType: infoOut.keyDataType, dataSize: infoOut.keyDataSize, bytes: rawBytes)
    }
}

enum AppleSmartBatteryParser {
    static func signedInt64(_ value: Any?) -> Int64? {
        if let num = value as? NSNumber {
            // IOKit 负电流或负功率常以 64 位二进制补码存储，需通过 uint64Value 还原有符号值。
            return Int64(bitPattern: num.uint64Value)
        }
        return nil
    }

    static func parse(_ props: [String: Any]) -> BatteryTelemetry? {
        if let installed = props["BatteryInstalled"] as? Bool, !installed {
            return nil
        }
        guard let currentCap = signedInt64(props["CurrentCapacity"]),
            let maxCap = signedInt64(props["MaxCapacity"]),
            maxCap > 0
        else { return nil }

        let levelPercent = max(0, min(100, Int((Double(currentCap) * 100.0 / Double(maxCap)).rounded())))
        let isCharging = (props["IsCharging"] as? Bool) ?? false
        let externalConnected = (props["ExternalConnected"] as? Bool) ?? false

        let adapterDict = props["AdapterDetails"] as? [String: Any]
        let adapterWatts = signedInt64(adapterDict?["Watts"]).flatMap { $0 > 0 ? Int($0) : nil }
        let adapterName = (adapterDict?["Name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let telemetry = props["PowerTelemetryData"] as? [String: Any]
        let systemPowerInWatts = signedInt64(telemetry?["SystemPowerIn"]).flatMap {
            $0 >= 0 ? Double($0) / 1000.0 : nil
        }
        let systemLoadWatts = signedInt64(telemetry?["SystemLoad"]).flatMap {
            $0 >= 0 ? Double($0) / 1000.0 : nil
        }

        let voltageMV = signedInt64(props["Voltage"])
        let amperageMA = signedInt64(props["InstantAmperage"]) ?? signedInt64(props["Amperage"])
        let batteryPowerWatts: Double?
        if let rawBatMW = signedInt64(telemetry?["BatteryPower"]) {
            batteryPowerWatts = Double(rawBatMW) / 1000.0
        } else if let v = voltageMV, let a = amperageMA, v > 0 {
            batteryPowerWatts = Double(v) * Double(a) / 1_000_000.0
        } else {
            batteryPowerWatts = nil
        }

        let rawRemaining: Int64?
        if externalConnected {
            rawRemaining = signedInt64(props["AvgTimeToFull"])
        } else {
            rawRemaining = signedInt64(props["AvgTimeToEmpty"]) ?? signedInt64(props["TimeRemaining"])
        }
        let timeRemainingMinutes: Int?
        if let r = rawRemaining, r > 0, r < 65_535 {
            timeRemainingMinutes = Int(r)
        } else {
            timeRemainingMinutes = nil
        }

        let cycleCount = signedInt64(props["CycleCount"]).flatMap { $0 >= 0 ? Int($0) : nil }
        let batteryData = props["BatteryData"] as? [String: Any]
        let designCapacity =
            signedInt64(props["DesignCapacity"]) ?? signedInt64(batteryData?["DesignCapacity"])
        let nominalMax =
            signedInt64(props["NominalChargeCapacity"])
            ?? signedInt64(batteryData?["NominalChargeCapacity"])
            ?? signedInt64(props["AppleRawMaxCapacity"])
            ?? signedInt64(batteryData?["AppleRawMaxCapacity"])
        let healthPercent: Int?
        if let design = designCapacity, let actual = nominalMax, design > 0, actual > 0 {
            healthPercent = max(1, min(100, Int((Double(actual) * 100.0 / Double(design)).rounded())))
        } else {
            healthPercent = nil
        }

        let rawCurrentCap: Int64? =
            signedInt64(props["AppleRawCurrentCapacity"])
            ?? signedInt64(batteryData?["AppleRawCurrentCapacity"])
            ?? signedInt64(batteryData?["RemainingCapacity"])
        let rawCurrentCapacityMAh = rawCurrentCap.flatMap { $0 > 0 ? Int($0) : nil }
        let nominalMaxCapacityMAh = nominalMax.flatMap { $0 > 0 ? Int($0) : nil }
        let resolvedVoltageMV: Int64? = voltageMV ?? signedInt64(props["AppleRawBatteryVoltage"])
        let validVoltageMV = resolvedVoltageMV.flatMap { $0 > 0 ? Int($0) : nil }

        return BatteryTelemetry(
            levelPercent: levelPercent,
            isCharging: isCharging,
            externalConnected: externalConnected,
            adapterWatts: adapterWatts,
            adapterName: adapterName?.isEmpty == true ? nil : adapterName,
            systemPowerInWatts: systemPowerInWatts,
            batteryPowerWatts: batteryPowerWatts,
            systemLoadWatts: systemLoadWatts,
            timeRemainingMinutes: timeRemainingMinutes,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            rawCurrentCapacityMAh: rawCurrentCapacityMAh,
            nominalMaxCapacityMAh: nominalMaxCapacityMAh,
            voltageMV: validVoltageMV
        )
    }

    static func readLive() -> BatteryTelemetry? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
            let props = propsRef?.takeRetainedValue() as? [String: Any]
        else { return nil }
        return parse(props)
    }
}

struct LiveSystemEnergyReader: SystemEnergyReadingProvider {
    func read() -> SystemEnergyReading {
        let smc = AppleSMCReader.readPowerKeys()
        let battery = AppleSmartBatteryParser.readLive()
        let info = ProcessInfo.processInfo
        return SystemEnergyReading.compose(
            smcSystemWatts: smc.systemWatts,
            smcAdapterWatts: smc.adapterWatts,
            battery: battery,
            thermalState: EnergyThermalState(info.thermalState),
            isLowPowerModeEnabled: info.isLowPowerModeEnabled
        )
    }

    func readBatteryOnly() -> BatteryTelemetry? {
        AppleSmartBatteryParser.readLive()
    }
}

// 基于内核 PMU 真实累计能耗（纳焦）的 1 小时滑动窗口追踪器，稀疏打点并自动清理退出进程。
struct EnergyWindowTracker: Sendable {
    struct Checkpoint: Equatable, Sendable {
        let time: Date
        let energyNJ: UInt64
    }

    let windowSeconds: TimeInterval
    let checkpointInterval: TimeInterval
    private(set) var startedAt: Date?
    private var checkpoints: [ProcessID: [Checkpoint]] = [:]

    init(windowSeconds: TimeInterval = 3_600, checkpointInterval: TimeInterval = 30) {
        self.windowSeconds = windowSeconds
        self.checkpointInterval = checkpointInterval
    }

    mutating func reset() {
        startedAt = nil
        checkpoints.removeAll(keepingCapacity: true)
    }

    func observedWindowSeconds(at now: Date) -> TimeInterval {
        guard let startedAt else { return 0 }
        return min(windowSeconds, max(0, now.timeIntervalSince(startedAt)))
    }

    mutating func record(
        samples: [(id: ProcessID, totalEnergyNJ: UInt64)],
        now: Date
    ) -> [ProcessID: Double] {
        if startedAt == nil {
            startedAt = now
        }
        let cutoff = now.addingTimeInterval(-windowSeconds)
        let effectiveStart = max(startedAt ?? now, cutoff)
        var nextCheckpoints = [ProcessID: [Checkpoint]](minimumCapacity: samples.count)
        var results = [ProcessID: Double](minimumCapacity: samples.count)

        for (id, currentNJ) in samples {
            var history = checkpoints[id] ?? []
            if let last = history.last {
                if now.timeIntervalSince(last.time) >= checkpointInterval {
                    history.append(Checkpoint(time: now, energyNJ: currentNJ))
                }
            } else {
                history.append(Checkpoint(time: now, energyNJ: currentNJ))
            }

            // 仅保留窗口边界之前的最后一个锚点及窗口内所有检查点，防止内存无限增长。
            if let firstInsideIdx = history.firstIndex(where: { $0.time > cutoff }) {
                let keepFrom = max(0, firstInsideIdx - 1)
                if keepFrom > 0 {
                    history.removeFirst(keepFrom)
                }
            } else if history.count > 1 {
                history = [history.last!]
            }
            nextCheckpoints[id] = history

            let procStart = Date(timeIntervalSince1970: Double(id.start) / 1_000_000.0)
            if procStart >= effectiveStart {
                // 进程完全诞生于当前统计窗口内，其自启动以来的全部内核能耗均属于本窗口。
                results[id] = Double(currentNJ) / 1_000_000_000.0
                continue
            }

            guard let baseline = baselineEnergy(in: history, cutoff: cutoff, now: now, currentNJ: currentNJ) else {
                continue
            }
            let delta = max(0, Double(currentNJ) - baseline)
            results[id] = delta / 1_000_000_000.0
        }

        checkpoints = nextCheckpoints
        return results
    }

    private func baselineEnergy(
        in history: [Checkpoint],
        cutoff: Date,
        now: Date,
        currentNJ: UInt64
    ) -> Double? {
        guard let first = history.first else { return nil }
        if history.count == 1 && now.timeIntervalSince(first.time) <= 0 {
            return nil
        }
        if first.time > cutoff {
            return Double(first.energyNJ)
        }
        // 找到跨越 cutoff 边界的相邻两点做线性插值，得到精确的 1 小时前基线。
        if history.count >= 2, history[0].time <= cutoff, history[1].time > cutoff {
            return interpolate(from: history[0], to: history[1], at: cutoff)
        }
        let anchor = history.last ?? first
        if anchor.time <= cutoff, now > anchor.time {
            return interpolate(
                from: anchor, to: Checkpoint(time: now, energyNJ: currentNJ), at: cutoff)
        }
        return Double(first.energyNJ)
    }

    private func interpolate(from a: Checkpoint, to b: Checkpoint, at target: Date) -> Double {
        let span = b.time.timeIntervalSince(a.time)
        guard span > 0, b.energyNJ >= a.energyNJ else { return Double(a.energyNJ) }
        let ratio = min(1, max(0, target.timeIntervalSince(a.time) / span))
        return Double(a.energyNJ) + Double(b.energyNJ - a.energyNJ) * ratio
    }
}

struct EnergyCycleSummary: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case onBattery
        case recentBatteryCarryover
        case pluggedAdaptive
        case pluggedActiveFallback
    }

    let mode: Mode
    let elapsedSeconds: TimeInterval
    let activeSeconds: TimeInterval
    let batteryDropPercent: Int?
    let targetBudgetWh: Double?
    let accumulatedWh: Double?
    let isWarmingUp: Bool

    var compactBadge: String {
        let dur = EnergyFormat.shortDuration(
            mode == .pluggedAdaptive || mode == .pluggedActiveFallback
                ? activeSeconds : elapsedSeconds)
        switch mode {
        case .onBattery:
            return "拔电 \(dur)"
        case .recentBatteryCarryover:
            return "上轮拔电 \(dur)"
        case .pluggedAdaptive, .pluggedActiveFallback:
            return isWarmingUp ? "已采 \(dur)" : "近 \(dur)"
        }
    }

    var footerDescription: String {
        let dur = EnergyFormat.shortDuration(
            mode == .pluggedAdaptive || mode == .pluggedActiveFallback
                ? activeSeconds : elapsedSeconds)
        switch mode {
        case .onBattery:
            if let drop = batteryDropPercent, drop >= 1 {
                return "本轮（拔电 \(dur) · 掉电 \(drop)%）"
            }
            return "本轮（拔电以来 \(dur)）"
        case .recentBatteryCarryover:
            if let drop = batteryDropPercent, drop >= 1 {
                return "本轮（上轮拔电以来 \(dur) · 曾掉电 \(drop)%）"
            }
            return "本轮（上轮拔电以来 \(dur)）"
        case .pluggedAdaptive:
            if isWarmingUp {
                return "本轮（已采 \(dur) · 等效满电动态窗）"
            }
            return "本轮（近 \(dur) · 等效满电动态窗）"
        case .pluggedActiveFallback:
            if isWarmingUp {
                return "本轮（已采 \(dur)）"
            }
            return "本轮（近 \(dur) 活跃使用）"
        }
    }

    var columnTooltip: String {
        switch mode {
        case .onBattery:
            let dur = EnergyFormat.shortDuration(elapsedSeconds)
            let dropText = (batteryDropPercent ?? 0) >= 1 ? "，累计掉电 \(batteryDropPercent!)%" : ""
            return "本轮动态能耗：当前处于电池供电，统计自上次断开电源以来（\(dur)\(dropText)）各进程累计能耗；合盖休眠不断档"
        case .recentBatteryCarryover:
            let dur = EnergyFormat.shortDuration(elapsedSeconds)
            let dropText = (batteryDropPercent ?? 0) >= 1 ? "（曾掉电 \(batteryDropPercent!)%）" : ""
            return "本轮动态能耗：刚从电池切换至插电，继续锁定上轮拔电起点（已涵盖 \(dur)\(dropText)），便于排查刚才的耗电元凶"
        case .pluggedAdaptive:
            let dur = EnergyFormat.shortDuration(activeSeconds)
            let budgetText: String
            if let target = targetBudgetWh {
                budgetText = String(format: "（按 %.0f Wh 等效满电预算自适应，夹紧 2h~10h）", target)
            } else {
                budgetText = "（按等效满电预算自适应，夹紧 2h~10h）"
            }
            if isWarmingUp {
                return "本轮动态能耗：当前插电稳态，已采集 \(dur)\(budgetText)；高负载自动收紧窗口，轻负载自动拉长"
            }
            return "本轮动态能耗：当前插电稳态，动态回溯近 \(dur) 活跃使用\(budgetText)；高负载自动收紧窗口，轻负载自动拉长"
        case .pluggedActiveFallback:
            let dur = EnergyFormat.shortDuration(activeSeconds)
            if isWarmingUp {
                return "本轮动态能耗：已采集 \(dur) 活跃使用（满载后自动追踪近 6h 活跃使用，自动剔除休眠空洞）"
            }
            return "本轮动态能耗：动态追踪近 \(dur) 活跃使用（自动剔除休眠空洞）"
        }
    }
}

// 三工况自适应本轮能耗追踪器：
// 1. 电池模式：锁定本次拔电时刻（拔电快照支持最长 24h，合盖休眠不清空）；
// 2. 刚从有效电池消耗切至插电：在回溯保护期内锁定上轮拔电起点，不稀释刚才的掉电真凶；
// 3. 长期插电 / 台式 Mac：按电池满电容量等效消耗动态回溯（夹紧 2h~10h 活跃时长），无传感回退至 6h 活跃窗。
struct EnergyCycleTracker: Sendable {
    struct Configuration: Equatable, Sendable {
        var maxRetentionSeconds: TimeInterval = 12 * 3_600
        var maxBatterySessionSeconds: TimeInterval = 24 * 3_600
        var checkpointInterval: TimeInterval = 120
        var sleepGapThreshold: TimeInterval = 300
        var briefPlugGlitchSeconds: TimeInterval = 60
        var minCarryoverDropPercent: Int = 15
        var minCarryoverDischargeSeconds: TimeInterval = 30 * 60
        var carryoverBaseDuration: TimeInterval = 2 * 3_600
        var carryoverChargingMaxDuration: TimeInterval = 3 * 3_600
        var carryoverChargedLevel: Int = 90
        var budgetFraction: Double = 0.85
        var minAdaptiveActiveSeconds: TimeInterval = 2 * 3_600
        var maxAdaptiveActiveSeconds: TimeInterval = 10 * 3_600
        var fallbackActiveSeconds: TimeInterval = 6 * 3_600
    }

    private struct BatterySession: Sendable {
        let startTime: Date
        let startLevelPercent: Int
        var lowestLevelPercent: Int
        var activeDischargeSeconds: TimeInterval
        var baselineByProcess: [ProcessID: UInt64]
    }

    private struct CompletedBatteryCarryover: Sendable {
        let unplugTime: Date
        let pluggedInAt: Date
        let dropPercent: Int
        let activeDischargeSeconds: TimeInterval
        var baselineByProcess: [ProcessID: UInt64]
        let startLevelPercent: Int
        let lowestLevelPercent: Int
    }

    private struct PowerSegment: Sendable {
        let start: Date
        var end: Date
        var activeSeconds: TimeInterval
        var systemWh: Double?
    }

    let config: Configuration
    private(set) var startedAt: Date?
    private var lastSampleTime: Date?
    private var lastKnownBatteryFullWh: Double?
    private var currentBatterySession: BatterySession?
    private var recentCarryover: CompletedBatteryCarryover?
    private var lastBriefPlug: (pluggedAt: Date, session: BatterySession)?
    private var processHistory: [ProcessID: [EnergyWindowTracker.Checkpoint]] = [:]
    private var powerSegments: [PowerSegment] = []

    init(config: Configuration = Configuration()) {
        self.config = config
    }

    mutating func handleSleepInterruption() {
        // 仅断开相邻样本的连续性，绝不清空拔电快照与历史检查点，保证合盖休眠后本轮能耗无缝延续。
        lastSampleTime = nil
    }

    mutating func reset() {
        startedAt = nil
        lastSampleTime = nil
        lastKnownBatteryFullWh = nil
        currentBatterySession = nil
        recentCarryover = nil
        lastBriefPlug = nil
        processHistory.removeAll(keepingCapacity: true)
        powerSegments.removeAll(keepingCapacity: true)
    }

    mutating func record(
        samples: [(id: ProcessID, totalEnergyNJ: UInt64)],
        energy: SystemEnergyReading?,
        now: Date
    ) -> (joules: [ProcessID: Double], summary: EnergyCycleSummary) {
        if startedAt == nil {
            startedAt = now
        }
        let dt = advanceTimeline(energy: energy, now: now)
        updatePowerState(samples: samples, battery: energy?.battery, dt: dt, now: now)
        updateProcessHistory(samples: samples, now: now)

        let activeSnapshot = Set(samples.map(\.id))
        if var session = currentBatterySession {
            session.baselineByProcess = session.baselineByProcess.filter {
                activeSnapshot.contains($0.key)
            }
            currentBatterySession = session
        }
        if var carryover = recentCarryover {
            carryover.baselineByProcess = carryover.baselineByProcess.filter {
                activeSnapshot.contains($0.key)
            }
            recentCarryover = carryover
        }

        // 1. 工况一：电池供电中
        if let session = currentBatterySession {
            let clampedAnchor = max(session.startTime, now.addingTimeInterval(-config.maxBatterySessionSeconds))
            let useSessionBaseline = now.timeIntervalSince(session.startTime) <= config.maxBatterySessionSeconds
            let joules = computeProcessJoules(
                samples: samples,
                anchor: clampedAnchor,
                now: now,
                baselineSnapshot: useSessionBaseline ? session.baselineByProcess : nil
            )
            let drop = max(0, session.startLevelPercent - session.lowestLevelPercent)
            let summary = EnergyCycleSummary(
                mode: .onBattery,
                elapsedSeconds: max(0, now.timeIntervalSince(clampedAnchor)),
                activeSeconds: session.activeDischargeSeconds,
                batteryDropPercent: drop,
                targetBudgetWh: nil,
                accumulatedWh: nil,
                isWarmingUp: false
            )
            return (joules, summary)
        }

        // 2. 工况二：刚从有效电池使用切至插电的回溯保护期
        if let carryover = recentCarryover,
            isCarryoverActive(carryover, battery: energy?.battery, now: now)
        {
            let clampedAnchor = max(carryover.unplugTime, now.addingTimeInterval(-config.maxBatterySessionSeconds))
            let useCarryoverBaseline =
                now.timeIntervalSince(carryover.unplugTime) <= config.maxBatterySessionSeconds
            let joules = computeProcessJoules(
                samples: samples,
                anchor: clampedAnchor,
                now: now,
                baselineSnapshot: useCarryoverBaseline ? carryover.baselineByProcess : nil
            )
            let summary = EnergyCycleSummary(
                mode: .recentBatteryCarryover,
                elapsedSeconds: max(0, now.timeIntervalSince(clampedAnchor)),
                activeSeconds: activeDuration(since: clampedAnchor),
                batteryDropPercent: carryover.dropPercent,
                targetBudgetWh: nil,
                accumulatedWh: nil,
                isWarmingUp: false
            )
            return (joules, summary)
        } else {
            recentCarryover = nil
        }

        // 3. 工况三：长期插电（等效满电动态回溯）或台式 Mac（活跃时长回退）
        let resolvedFullWh = energy?.battery?.fullChargeWattHours ?? lastKnownBatteryFullWh
        let hasPowerData = powerSegments.contains { ($0.systemWh ?? 0) > 0 }
        if let fullWh = resolvedFullWh, hasPowerData {
            let targetWh = fullWh * config.budgetFraction
            let window = resolveAdaptiveWindow(targetWh: targetWh, now: now)
            let joules = computeProcessJoules(
                samples: samples, anchor: window.anchor, now: now, baselineSnapshot: nil)
            let summary = EnergyCycleSummary(
                mode: .pluggedAdaptive,
                elapsedSeconds: max(0, now.timeIntervalSince(window.anchor)),
                activeSeconds: window.activeSeconds,
                batteryDropPercent: nil,
                targetBudgetWh: targetWh,
                accumulatedWh: window.accumulatedWh,
                isWarmingUp: window.isWarmingUp
            )
            return (joules, summary)
        }

        let fallback = resolveFallbackActiveWindow(now: now)
        let joules = computeProcessJoules(
            samples: samples, anchor: fallback.anchor, now: now, baselineSnapshot: nil)
        let summary = EnergyCycleSummary(
            mode: .pluggedActiveFallback,
            elapsedSeconds: max(0, now.timeIntervalSince(fallback.anchor)),
            activeSeconds: fallback.activeSeconds,
            batteryDropPercent: nil,
            targetBudgetWh: nil,
            accumulatedWh: nil,
            isWarmingUp: fallback.isWarmingUp
        )
        return (joules, summary)
    }

    private mutating func advanceTimeline(energy: SystemEnergyReading?, now: Date) -> TimeInterval {
        if let fullWh = energy?.battery?.fullChargeWattHours {
            lastKnownBatteryFullWh = fullWh
        }
        guard let prev = lastSampleTime else {
            lastSampleTime = now
            return 0
        }
        let rawDt = now.timeIntervalSince(prev)
        lastSampleTime = now
        guard rawDt > 0, rawDt <= config.sleepGapThreshold else {
            return 0
        }

        let segmentWh: Double?
        if let watts = energy?.systemPowerWatts, watts.isFinite, (0.5...500.0).contains(watts) {
            segmentWh = watts * rawDt / 3_600.0
        } else {
            segmentWh = nil
        }

        if var last = powerSegments.last,
            last.end == prev,
            now.timeIntervalSince(last.start) <= config.checkpointInterval,
            (last.systemWh != nil) == (segmentWh != nil)
        {
            last.end = now
            last.activeSeconds += rawDt
            if let addWh = segmentWh {
                last.systemWh = (last.systemWh ?? 0) + addWh
            }
            powerSegments[powerSegments.count - 1] = last
        } else {
            powerSegments.append(
                PowerSegment(start: prev, end: now, activeSeconds: rawDt, systemWh: segmentWh))
        }

        let cutoff = now.addingTimeInterval(-config.maxRetentionSeconds)
        if let firstKeep = powerSegments.firstIndex(where: { $0.end > cutoff }), firstKeep > 0 {
            powerSegments.removeFirst(firstKeep)
        } else if powerSegments.allSatisfy({ $0.end <= cutoff }) {
            powerSegments.removeAll(keepingCapacity: true)
        }
        return rawDt
    }

    private mutating func updatePowerState(
        samples: [(id: ProcessID, totalEnergyNJ: UInt64)],
        battery: BatteryTelemetry?,
        dt: TimeInterval,
        now: Date
    ) {
        guard let battery else {
            currentBatterySession = nil
            lastBriefPlug = nil
            return
        }

        if !battery.externalConnected {
            if var session = currentBatterySession {
                session.lowestLevelPercent = min(session.lowestLevelPercent, battery.levelPercent)
                session.activeDischargeSeconds += dt
                currentBatterySession = session
            } else if let glitch = lastBriefPlug,
                now.timeIntervalSince(glitch.pluggedAt) <= config.briefPlugGlitchSeconds,
                battery.levelPercent <= glitch.session.lowestLevelPercent + 1
            {
                // 电源线短时误碰（<= 60s 且电量未明显回升）平滑延续原电池周期。
                var resumed = glitch.session
                resumed.lowestLevelPercent = min(resumed.lowestLevelPercent, battery.levelPercent)
                resumed.activeDischargeSeconds += dt
                currentBatterySession = resumed
                lastBriefPlug = nil
            } else {
                var baseline = [ProcessID: UInt64](minimumCapacity: samples.count)
                for (id, nj) in samples {
                    baseline[id] = nj
                }
                currentBatterySession = BatterySession(
                    startTime: now,
                    startLevelPercent: battery.levelPercent,
                    lowestLevelPercent: battery.levelPercent,
                    activeDischargeSeconds: 0,
                    baselineByProcess: baseline
                )
                lastBriefPlug = nil
            }
            recentCarryover = nil
        } else {
            if let session = currentBatterySession {
                let drop = max(0, session.startLevelPercent - session.lowestLevelPercent)
                lastBriefPlug = (now, session)
                if drop >= config.minCarryoverDropPercent
                    || session.activeDischargeSeconds >= config.minCarryoverDischargeSeconds
                {
                    recentCarryover = CompletedBatteryCarryover(
                        unplugTime: session.startTime,
                        pluggedInAt: now,
                        dropPercent: drop,
                        activeDischargeSeconds: session.activeDischargeSeconds,
                        baselineByProcess: session.baselineByProcess,
                        startLevelPercent: session.startLevelPercent,
                        lowestLevelPercent: session.lowestLevelPercent
                    )
                }
                currentBatterySession = nil
            } else if let glitch = lastBriefPlug,
                now.timeIntervalSince(glitch.pluggedAt) > config.briefPlugGlitchSeconds
            {
                lastBriefPlug = nil
            }
        }
    }

    private func isCarryoverActive(
        _ carryover: CompletedBatteryCarryover,
        battery: BatteryTelemetry?,
        now: Date
    ) -> Bool {
        guard now.timeIntervalSince(carryover.unplugTime) <= config.maxBatterySessionSeconds else {
            return false
        }
        let pluggedElapsed = now.timeIntervalSince(carryover.pluggedInAt)
        guard pluggedElapsed >= 0 else { return false }
        if pluggedElapsed < config.carryoverBaseDuration {
            return true
        }
        if let level = battery?.levelPercent, level < config.carryoverChargedLevel,
            pluggedElapsed < config.carryoverChargingMaxDuration
        {
            return true
        }
        return false
    }

    private func resolveAdaptiveWindow(
        targetWh: Double,
        now: Date
    ) -> (anchor: Date, activeSeconds: TimeInterval, accumulatedWh: Double, isWarmingUp: Bool) {
        var accActive: TimeInterval = 0
        var accWh: Double = 0
        for seg in powerSegments.reversed() {
            let segWh = seg.systemWh ?? 0
            let nextActive = accActive + seg.activeSeconds
            let nextWh = accWh + segWh

            // 1. 超过最大活跃窗口（10h）时按活跃时长精确截断。
            if nextActive >= config.maxAdaptiveActiveSeconds {
                let needActive = max(0, config.maxAdaptiveActiveSeconds - accActive)
                let frac = seg.activeSeconds > 0 ? min(1, needActive / seg.activeSeconds) : 1
                let span = seg.end.timeIntervalSince(seg.start)
                let anchor = seg.end.addingTimeInterval(-span * frac)
                return (anchor, config.maxAdaptiveActiveSeconds, accWh + segWh * frac, false)
            }

            // 2. 已跨过最小活跃窗口（2h）且达到等效满电预算（0.85 * fullWh）。
            if nextActive >= config.minAdaptiveActiveSeconds && nextWh >= targetWh {
                let needActiveFrac: Double
                if accActive < config.minAdaptiveActiveSeconds && seg.activeSeconds > 0 {
                    needActiveFrac = (config.minAdaptiveActiveSeconds - accActive) / seg.activeSeconds
                } else {
                    needActiveFrac = 0
                }
                let needWhFrac: Double
                if accWh < targetWh && segWh > 0 {
                    needWhFrac = (targetWh - accWh) / segWh
                } else {
                    needWhFrac = 0
                }
                let frac = min(1, max(0, max(needActiveFrac, needWhFrac)))
                let span = seg.end.timeIntervalSince(seg.start)
                let anchor = seg.end.addingTimeInterval(-span * frac)
                return (
                    anchor,
                    accActive + seg.activeSeconds * frac,
                    accWh + segWh * frac,
                    false
                )
            }

            accActive = nextActive
            accWh = nextWh
        }
        let anchor = startedAt ?? now
        return (anchor, accActive, accWh, true)
    }

    private func resolveFallbackActiveWindow(
        now: Date
    ) -> (anchor: Date, activeSeconds: TimeInterval, isWarmingUp: Bool) {
        var accActive: TimeInterval = 0
        for seg in powerSegments.reversed() {
            let nextActive = accActive + seg.activeSeconds
            if nextActive >= config.fallbackActiveSeconds {
                let needActive = max(0, config.fallbackActiveSeconds - accActive)
                let frac = seg.activeSeconds > 0 ? min(1, needActive / seg.activeSeconds) : 1
                let span = seg.end.timeIntervalSince(seg.start)
                let anchor = seg.end.addingTimeInterval(-span * frac)
                return (anchor, config.fallbackActiveSeconds, false)
            }
            accActive = nextActive
        }
        let anchor = startedAt ?? now
        return (anchor, accActive, true)
    }

    private func activeDuration(since anchor: Date) -> TimeInterval {
        var total: TimeInterval = 0
        for seg in powerSegments.reversed() {
            if seg.end <= anchor { break }
            if seg.start >= anchor {
                total += seg.activeSeconds
            } else {
                let span = seg.end.timeIntervalSince(seg.start)
                let overlap = seg.end.timeIntervalSince(anchor)
                let frac = span > 0 ? min(1, max(0, overlap / span)) : 0
                total += seg.activeSeconds * frac
                break
            }
        }
        return total
    }

    private mutating func updateProcessHistory(
        samples: [(id: ProcessID, totalEnergyNJ: UInt64)],
        now: Date
    ) {
        let cutoff = now.addingTimeInterval(-config.maxRetentionSeconds)
        var nextHistory = [ProcessID: [EnergyWindowTracker.Checkpoint]](minimumCapacity: samples.count)
        for (id, currentNJ) in samples {
            var history = processHistory[id] ?? []
            if let last = history.last {
                if now.timeIntervalSince(last.time) >= config.checkpointInterval {
                    history.append(EnergyWindowTracker.Checkpoint(time: now, energyNJ: currentNJ))
                }
            } else {
                history.append(EnergyWindowTracker.Checkpoint(time: now, energyNJ: currentNJ))
            }
            if let firstInside = history.firstIndex(where: { $0.time > cutoff }) {
                let keepFrom = max(0, firstInside - 1)
                if keepFrom > 0 { history.removeFirst(keepFrom) }
            } else if history.count > 1 {
                history = [history.last!]
            }
            nextHistory[id] = history
        }
        processHistory = nextHistory
    }

    private func computeProcessJoules(
        samples: [(id: ProcessID, totalEnergyNJ: UInt64)],
        anchor: Date,
        now: Date,
        baselineSnapshot: [ProcessID: UInt64]?
    ) -> [ProcessID: Double] {
        let effectiveStart = max(startedAt ?? now, anchor)
        var results = [ProcessID: Double](minimumCapacity: samples.count)
        for (id, currentNJ) in samples {
            let procStart = Date(timeIntervalSince1970: Double(id.start) / 1_000_000.0)
            if procStart >= effectiveStart {
                results[id] = Double(currentNJ) / 1_000_000_000.0
                continue
            }
            if let baseNJ = baselineSnapshot?[id] {
                if now > effectiveStart {
                    let delta = currentNJ >= baseNJ ? Double(currentNJ - baseNJ) : 0
                    results[id] = delta / 1_000_000_000.0
                }
                continue
            }
            guard let history = processHistory[id],
                let baseline = interpolateBaseline(in: history, cutoff: anchor, now: now, currentNJ: currentNJ)
            else {
                continue
            }
            let delta = max(0, Double(currentNJ) - baseline)
            results[id] = delta / 1_000_000_000.0
        }
        return results
    }

    private func interpolateBaseline(
        in history: [EnergyWindowTracker.Checkpoint],
        cutoff: Date,
        now: Date,
        currentNJ: UInt64
    ) -> Double? {
        guard let first = history.first else { return nil }
        if history.count == 1 && now.timeIntervalSince(first.time) <= 0 {
            return nil
        }
        if first.time > cutoff {
            return Double(first.energyNJ)
        }
        // 查找最后一个 <= cutoff 的点与下一个点做精确线性插值（支持任意动态 anchor，而非仅支持 history[0]）。
        var lowerIdx = 0
        for idx in 0..<history.count {
            if history[idx].time <= cutoff {
                lowerIdx = idx
            } else {
                break
            }
        }
        let lower = history[lowerIdx]
        if lowerIdx + 1 < history.count {
            let upper = history[lowerIdx + 1]
            return interpolate(from: lower, to: upper, at: cutoff)
        }
        if now > lower.time {
            return interpolate(
                from: lower,
                to: EnergyWindowTracker.Checkpoint(time: now, energyNJ: currentNJ),
                at: cutoff
            )
        }
        return Double(lower.energyNJ)
    }

    private func interpolate(
        from a: EnergyWindowTracker.Checkpoint,
        to b: EnergyWindowTracker.Checkpoint,
        at target: Date
    ) -> Double {
        let span = b.time.timeIntervalSince(a.time)
        guard span > 0, b.energyNJ >= a.energyNJ else { return Double(a.energyNJ) }
        let ratio = min(1, max(0, target.timeIntervalSince(a.time) / span))
        return Double(a.energyNJ) + Double(b.energyNJ - a.energyNJ) * ratio
    }
}

// 三阶段渐进式电池续航估算器：
// 0~2m 参考系统芯片值 -> 2~15m 与抗脉冲渐进 EMA 平滑功耗融合 -> >=15m 叠加长期库仑计掉电速率校准，并隔离休眠断层。
struct BatteryRuntimeEstimator: Sendable {
    private struct CapacityAnchor: Sendable {
        let activeTime: TimeInterval
        let remainingWh: Double
    }

    static let warmupDuration: TimeInterval = 120
    static let steadyDuration: TimeInterval = 900
    static let maxContinuousGap: TimeInterval = 180
    static let longTermWindow: TimeInterval = 1_800
    static let minLongTermSpan: TimeInterval = 600

    private(set) var activeDischargeSeconds: TimeInterval = 0
    private var lastSampleTime: Date?
    private var recentPowers: [Double] = []
    private var emaWatts: Double?
    private var capacityAnchors: [CapacityAnchor] = []
    private var lastRawMinutes: Double?

    var recommendedSamplingInterval: TimeInterval {
        if activeDischargeSeconds == 0 && lastSampleTime == nil {
            return 60
        }
        if activeDischargeSeconds < Self.warmupDuration {
            return 15
        }
        if activeDischargeSeconds < Self.steadyDuration {
            return 30
        }
        return 60
    }

    mutating func reset() {
        activeDischargeSeconds = 0
        lastSampleTime = nil
        recentPowers.removeAll(keepingCapacity: true)
        emaWatts = nil
        capacityAnchors.removeAll(keepingCapacity: true)
        lastRawMinutes = nil
    }

    mutating func handleSleepInterruption() {
        // 休眠期间不累计放电时长，清除瞬态缓冲和旧锚点，防止把合盖低功耗算进平均耗电造成续航虚标。
        lastSampleTime = nil
        recentPowers.removeAll(keepingCapacity: true)
        capacityAnchors.removeAll(keepingCapacity: true)
    }

    mutating func update(battery: BatteryTelemetry?, now: Date) -> BatteryRuntimeEstimate? {
        guard let battery, !battery.externalConnected, !battery.isCharging else {
            reset()
            return nil
        }

        let dt: TimeInterval
        if let prev = lastSampleTime {
            let rawDt = now.timeIntervalSince(prev)
            if rawDt < 0 {
                lastSampleTime = now
                dt = 0
            } else if rawDt > Self.maxContinuousGap {
                // 跨休眠或长时中断：不将断层时间计入放电时长，并重置容量掉电锚点。
                handleSleepInterruption()
                lastSampleTime = now
                dt = 0
            } else {
                activeDischargeSeconds += rawDt
                lastSampleTime = now
                dt = rawDt
            }
        } else {
            lastSampleTime = now
            dt = 0
        }

        // 1. 提取当前真实放电功率，先做 3 点中位数抑制 5~15 秒突发尖峰，再做渐进时间常数 EMA。
        if let rawPower = dischargePowerWatts(from: battery) {
            recentPowers.append(rawPower)
            if recentPowers.count > 3 {
                recentPowers.removeFirst(recentPowers.count - 3)
            }
            let filtered = median(recentPowers)
            if let existing = emaWatts, dt > 0 {
                let tau = min(300.0, max(60.0, 60.0 + 0.3 * activeDischargeSeconds))
                let beta = 1.0 - exp(-dt / tau)
                emaWatts = existing + (filtered - existing) * beta
            } else {
                emaWatts = filtered
            }
        }

        // 2. 记录物理剩余能量锚点，用于稳态期计算真实库仑计长期掉电速率。
        let remainingWh = battery.remainingWattHours
        if let remWh = remainingWh {
            if let last = capacityAnchors.last {
                if activeDischargeSeconds - last.activeTime >= 30 {
                    capacityAnchors.append(CapacityAnchor(activeTime: activeDischargeSeconds, remainingWh: remWh))
                }
            } else {
                capacityAnchors.append(CapacityAnchor(activeTime: activeDischargeSeconds, remainingWh: remWh))
            }
            let anchorCutoff = activeDischargeSeconds - Self.longTermWindow
            if let firstInside = capacityAnchors.firstIndex(where: { $0.activeTime > anchorCutoff }) {
                let keepFrom = max(0, firstInside - 1)
                if keepFrom > 0 { capacityAnchors.removeFirst(keepFrom) }
            }
        }

        // 3. 确定当前阶段与有效功耗。
        let stage: BatteryRuntimeEstimate.Stage
        if activeDischargeSeconds < Self.warmupDuration {
            stage = .systemWarmup
        } else if activeDischargeSeconds < Self.steadyDuration {
            stage = .blending
        } else {
            stage = .steady
        }

        let longTermWatts = computeLongTermWatts(currentWh: remainingWh)
        let effectiveWatts: Double?
        if stage == .steady, let longW = longTermWatts, let ema = emaWatts {
            effectiveWatts = 0.6 * longW + 0.4 * ema
        } else {
            effectiveWatts = emaWatts ?? longTermWatts
        }

        let modelMinutes: Double?
        if let remWh = remainingWh, let watts = effectiveWatts, watts >= 0.5 {
            modelMinutes = min(1_800, max(1, (remWh / watts) * 60.0))
        } else {
            modelMinutes = nil
        }

        let sysMinutes = battery.timeRemainingMinutes.map(Double.init)
        let rawMinutes: Double?
        switch stage {
        case .systemWarmup:
            rawMinutes = sysMinutes ?? modelMinutes
        case .blending:
            let alpha = min(
                1.0,
                max(
                    0.0,
                    (activeDischargeSeconds - Self.warmupDuration) / (Self.steadyDuration - Self.warmupDuration)))
            if let sys = sysMinutes, let model = modelMinutes {
                rawMinutes = (1.0 - alpha) * sys + alpha * model
            } else {
                rawMinutes = modelMinutes ?? sysMinutes
            }
        case .steady:
            rawMinutes = modelMinutes ?? sysMinutes
        }

        guard let targetRaw = rawMinutes else { return nil }

        // 4. 输出限速防抖：限制单次变化速率，避免负载波动时续航数字剧烈跳跃。
        let stabilizedRaw: Double
        if let prev = lastRawMinutes, dt > 0 {
            let maxDelta = max(3.0, (dt / 60.0) * 12.0)
            let delta = targetRaw - prev
            if abs(delta) > maxDelta {
                stabilizedRaw = prev + (delta > 0 ? maxDelta : -maxDelta)
            } else {
                stabilizedRaw = targetRaw
            }
        } else {
            stabilizedRaw = targetRaw
        }
        lastRawMinutes = stabilizedRaw

        let displayMinutes = Self.roundForDisplay(stabilizedRaw)
        return BatteryRuntimeEstimate(
            minutes: displayMinutes,
            stage: stage,
            activeDischargeSeconds: activeDischargeSeconds,
            smoothedWatts: effectiveWatts,
            systemMinutes: battery.timeRemainingMinutes
        )
    }

    static func roundForDisplay(_ rawMinutes: Double) -> Int {
        let clamped = max(1, rawMinutes)
        if clamped > 60 {
            return max(60, Int((clamped / 5.0).rounded()) * 5)
        }
        return Int(clamped.rounded())
    }

    private func dischargePowerWatts(from battery: BatteryTelemetry) -> Double? {
        if let batW = battery.batteryPowerWatts, batW.isFinite {
            let mag = abs(batW)
            if (0.5...200.0).contains(mag) { return mag }
        }
        if let loadW = battery.systemLoadWatts, loadW.isFinite, (0.5...200.0).contains(loadW) {
            return loadW
        }
        return nil
    }

    private func computeLongTermWatts(currentWh: Double?) -> Double? {
        guard let currentWh, let oldest = capacityAnchors.first else { return nil }
        let span = activeDischargeSeconds - oldest.activeTime
        guard span >= Self.minLongTermSpan else { return nil }
        let consumedWh = oldest.remainingWh - currentWh
        guard consumedWh >= 0.3 else { return nil }
        let watts = consumedWh / (span / 3_600.0)
        return (0.5...200.0).contains(watts) ? watts : nil
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
