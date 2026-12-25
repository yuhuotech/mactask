import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing

@testable import MacTask

struct EnergyAndWatchdogTests {
    @MainActor private func waitUntil(
        timeout: Duration = .seconds(5), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    // MARK: - 系统能耗模型、解码、电池解析与实测采集

    @Test func energyThermalStateFormattingAndSMCDecoder() {
        #expect(EnergyThermalState(.nominal) == .nominal)
        #expect(EnergyThermalState(.fair) == .fair)
        #expect(EnergyThermalState(.serious) == .serious)
        #expect(EnergyThermalState(.critical) == .critical)
        #expect(!EnergyThermalState.nominal.isElevated)
        #expect(!EnergyThermalState.fair.isElevated)
        #expect(EnergyThermalState.serious.isElevated)
        #expect(EnergyThermalState.critical.isElevated)
        #expect(EnergyThermalState.nominal.label == "散热正常")
        #expect(EnergyThermalState.fair.label == "轻度发热")
        #expect(EnergyThermalState.serious.label == "散热偏高")
        #expect(EnergyThermalState.critical.label == "严重过热")

        #expect(PowerSourceKind.smc.sourceLabel.contains("SMC"))
        #expect(PowerSourceKind.batteryTelemetry.sourceLabel.contains("遥测"))
        #expect(PowerSourceKind.batteryDischarge.sourceLabel.contains("放电"))
        #expect(PowerSourceKind.unavailable.sourceLabel.contains("未提供"))

        // EnergyFormat 全档位与异常值边界。
        #expect(EnergyFormat.systemWatts(-1) == "—")
        #expect(EnergyFormat.systemWatts(.nan) == "—")
        #expect(EnergyFormat.systemWatts(12.34) == "12.3 W")
        #expect(EnergyFormat.systemWatts(108.4) == "108 W")

        #expect(EnergyFormat.signedWatts(.infinity) == "—")
        #expect(EnergyFormat.signedWatts(0.01) == "0.0 W")
        #expect(EnergyFormat.signedWatts(5.44) == "+5.4 W")
        #expect(EnergyFormat.signedWatts(-11.26) == "-11.3 W")

        #expect(EnergyFormat.processWatts(-0.1) == "—")
        #expect(EnergyFormat.processWatts(0) == "0 mW")
        #expect(EnergyFormat.processWatts(0.0004) == "< 1 mW")
        #expect(EnergyFormat.processWatts(0.0052) == "5.2 mW")
        #expect(EnergyFormat.processWatts(0.185) == "185 mW")
        #expect(EnergyFormat.processWatts(1.42) == "1.42 W")
        #expect(EnergyFormat.processWatts(14.6) == "14.6 W")

        #expect(EnergyFormat.joules(-1) == "—")
        #expect(EnergyFormat.joules(240) == "240 J")
        #expect(EnergyFormat.joules(2_500) == "2.5 kJ")
        #expect(EnergyFormat.joules(7_200) == "2.00 Wh")

        #expect(EnergyFormat.wattHours(fromJoules: -1) == "—")
        #expect(EnergyFormat.wattHours(fromJoules: 0) == "0 mWh")
        #expect(EnergyFormat.wattHours(fromJoules: 0.1) == "< 0.1 mWh")
        #expect(EnergyFormat.wattHours(fromJoules: 1.8) == "0.5 mWh")
        #expect(EnergyFormat.wattHours(fromJoules: 18) == "5.0 mWh")
        #expect(EnergyFormat.wattHours(fromJoules: 720) == "200 mWh")
        #expect(EnergyFormat.wattHours(fromJoules: 5_400) == "1.50 Wh")
        #expect(EnergyFormat.wattHours(fromJoules: 43_200) == "12.0 Wh")

        #expect(EnergyFormat.windowDuration(25) == "已采集 25 秒")
        #expect(EnergyFormat.windowDuration(300) == "已采集 5 分钟")
        #expect(EnergyFormat.windowDuration(3_600) == "过去 1 小时")

        #expect(EnergyFormat.wakeupsPerSecond(-1) == "—")
        #expect(EnergyFormat.wakeupsPerSecond(0.02) == "0 /s")
        #expect(EnergyFormat.wakeupsPerSecond(2.4) == "2.4 /s")
        #expect(EnergyFormat.wakeupsPerSecond(48.2) == "48 /s")
        #expect(EnergyFormat.wakeupsPerSecond(1_500) == "1.5k /s")

        #expect(EnergyFormat.durationMinutes(0) == "—")
        #expect(EnergyFormat.durationMinutes(45) == "45m")
        #expect(EnergyFormat.durationMinutes(120) == "2h")
        #expect(EnergyFormat.durationMinutes(135) == "2h 15m")

        // SMC 浮点与定点数解码（flt / sp78 / fpe2 / 无效类型）。
        let fltVal: Float = 12.75
        let bits = fltVal.bitPattern
        let fltBytes: [UInt8] = [
            UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8((bits >> 24) & 0xFF),
        ]
        #expect(
            SMCValueDecoder.decodeWatts(dataType: SMCValueDecoder.fourCC("flt "), dataSize: 4, bytes: fltBytes)
                == 12.75)
        // sp78: 10.5 = 0x0A80
        #expect(
            SMCValueDecoder.decodeWatts(
                dataType: SMCValueDecoder.fourCC("sp78"), dataSize: 2, bytes: [0x0A, 0x80]) == 10.5)
        // fpe2: 20.25 = 81 = 0x0051
        #expect(
            SMCValueDecoder.decodeWatts(
                dataType: SMCValueDecoder.fourCC("fpe2"), dataSize: 2, bytes: [0x00, 0x51]) == 20.25)
        #expect(
            SMCValueDecoder.decodeWatts(dataType: SMCValueDecoder.fourCC("ui8 "), dataSize: 1, bytes: [1]) == nil)
        #expect(
            SMCValueDecoder.decodeWatts(dataType: SMCValueDecoder.fourCC("flt "), dataSize: 4, bytes: [0, 1])
                == nil)
    }

    @Test func batteryParserAndEnergyCompositionFallbacks() throws {
        // 1. 完整笔记本插电遥测解析。
        let pluggedProps: [String: Any] = [
            "BatteryInstalled": true,
            "CurrentCapacity": 82,
            "MaxCapacity": 100,
            "IsCharging": true,
            "ExternalConnected": true,
            "AvgTimeToFull": 35,
            "CycleCount": 135,
            "DesignCapacity": 6249,
            "NominalChargeCapacity": 6070,
            "AdapterDetails": [
                "Watts": 68,
                "Name": "70W USB-C Power Adapter ",
            ],
            "PowerTelemetryData": [
                "SystemPowerIn": 18336,
                "SystemLoad": 12586,
                "BatteryPower": 5750,
            ],
        ]
        let plugged = try #require(AppleSmartBatteryParser.parse(pluggedProps))
        #expect(plugged.levelPercent == 82)
        #expect(plugged.isCharging)
        #expect(plugged.externalConnected)
        #expect(plugged.adapterWatts == 68)
        #expect(plugged.adapterName == "70W USB-C Power Adapter")
        #expect(plugged.systemPowerInWatts == 18.336)
        #expect(plugged.systemLoadWatts == 12.586)
        #expect(plugged.batteryPowerWatts == 5.75)
        #expect(plugged.timeRemainingMinutes == 35)
        #expect(plugged.cycleCount == 135)
        #expect(plugged.healthPercent == 97)
        #expect(plugged.statusText == "充电中")
        #expect(plugged.compactBadgeText == "充电中 · 82%")

        // 2. 电池放电 + 64 位二进制补码负电流解析（无 PowerTelemetryData 兜底）。
        let negAmperage = NSNumber(value: UInt64(bitPattern: Int64(-1000)))
        let dischargeProps: [String: Any] = [
            "BatteryInstalled": true,
            "CurrentCapacity": 64,
            "MaxCapacity": 100,
            "IsCharging": false,
            "ExternalConnected": false,
            "Voltage": 12000,
            "InstantAmperage": negAmperage,
            "AvgTimeToEmpty": 195,
        ]
        let discharge = try #require(AppleSmartBatteryParser.parse(dischargeProps))
        #expect(discharge.batteryPowerWatts == -12.0)
        #expect(discharge.statusText == "电池供电")
        #expect(discharge.compactBadgeText == "电池 64% · 剩 3h 15m")

        // 无效剩余时间 (65535) 和满电状态。
        let fullProps: [String: Any] = [
            "CurrentCapacity": 100,
            "MaxCapacity": 100,
            "IsCharging": false,
            "ExternalConnected": true,
            "AvgTimeToFull": 65535,
        ]
        let full = try #require(AppleSmartBatteryParser.parse(fullProps))
        #expect(full.timeRemainingMinutes == nil)
        #expect(full.statusText == "已充满")
        #expect(full.compactBadgeText == "供电 · 100%")

        // 台式机无电池或非法容量返回 nil。
        #expect(AppleSmartBatteryParser.parse(["BatteryInstalled": false]) == nil)
        #expect(AppleSmartBatteryParser.parse(["CurrentCapacity": 50, "MaxCapacity": 0]) == nil)

        // 3. 分层合成优先级：SMC > BatteryTelemetry > BatteryDischarge > Unavailable。
        let fromSMC = SystemEnergyReading.compose(
            smcSystemWatts: 14.2, smcAdapterWatts: 20.0, battery: plugged,
            thermalState: .nominal, isLowPowerModeEnabled: false)
        #expect(fromSMC.powerSourceKind == .smc)
        #expect(fromSMC.systemPowerWatts == 14.2)
        #expect(fromSMC.adapterInputWatts == 18.336)
        #expect(fromSMC.loadLevel == .normal)
        #expect(fromSMC.powerFraction(referenceWatts: 60) != nil)

        let fromTelemetry = SystemEnergyReading.compose(
            smcSystemWatts: nil, smcAdapterWatts: 25.0, battery: plugged,
            thermalState: .serious, isLowPowerModeEnabled: true)
        #expect(fromTelemetry.powerSourceKind == .batteryTelemetry)
        #expect(fromTelemetry.systemPowerWatts == 12.586)
        #expect(fromTelemetry.loadLevel == .elevated)

        let fromDischarge = SystemEnergyReading.compose(
            smcSystemWatts: -5, smcAdapterWatts: 0, battery: discharge,
            thermalState: .nominal, isLowPowerModeEnabled: false)
        #expect(fromDischarge.powerSourceKind == .batteryDischarge)
        #expect(fromDischarge.systemPowerWatts == 12.0)

        let highLoad = SystemEnergyReading.compose(
            smcSystemWatts: 48.0, smcAdapterWatts: 65.0, battery: nil,
            thermalState: .critical, isLowPowerModeEnabled: false)
        #expect(highLoad.loadLevel == .critical)
        #expect(highLoad.adapterInputWatts == 65.0)

        let unavailable = SystemEnergyReading.compose(
            smcSystemWatts: nil, smcAdapterWatts: nil, battery: nil,
            thermalState: .nominal, isLowPowerModeEnabled: false)
        #expect(unavailable.powerSourceKind == .unavailable)
        #expect(!unavailable.hasAnyPowerData)
        #expect(unavailable.powerFraction() == nil)
        #expect(unavailable.loadLevel == .normal)
    }

    @Test func liveEnergySamplerProcessEnergySortingAndTheme() async throws {
        // 真实硬件读取烟雾验证。
        let liveReading = LiveSystemEnergyReader().read()
        #expect(liveReading.thermalState.label.isEmpty == false)
        _ = AppleSMCReader.readPowerKeys()
        _ = AppleSmartBatteryParser.readLive()

        // ProcessRow 能耗计算、排序与筛选。
        #expect(
            ProcessRow.energyWatts(
                currentNanojoules: 2_000_000_000, previousNanojoules: 1_000_000_000, elapsedSeconds: 2) == 0.5)
        #expect(ProcessRow.energyWatts(currentNanojoules: 10, previousNanojoules: nil, elapsedSeconds: 1) == nil)
        #expect(ProcessRow.energyWatts(currentNanojoules: 10, previousNanojoules: 20, elapsedSeconds: 1) == nil)
        #expect(ProcessRow.energyWatts(currentNanojoules: 20, previousNanojoules: 10, elapsedSeconds: 0) == nil)
        #expect(ProcessRow.rate(current: 50, previous: 10, elapsedSeconds: 2) == 20)
        #expect(ProcessRow.rate(current: 10, previous: 20, elapsedSeconds: 1) == nil)

        let r1 = ProcessRow(
            id: ProcessID(pid: 10, start: 1), name: "Alpha", cpu: 30, memory: 100,
            energyWatts: 2.5, energy1hJoules: 900, energyCycleJoules: 4_800, idleWakeupsPerSecond: 10)
        let r2 = ProcessRow(
            id: ProcessID(pid: 20, start: 1), name: "Beta", cpu: 50, memory: 200,
            energyWatts: 0.4, energy1hJoules: 2_400, energyCycleJoules: 2_600, idleWakeupsPerSecond: 80)
        let r3 = ProcessRow(
            id: ProcessID(pid: 30, start: 1), name: "Gamma", cpu: nil, memory: nil,
            energyWatts: nil, energy1hJoules: nil, energyCycleJoules: nil, idleWakeupsPerSecond: nil)
        let snap = Snapshot(rows: [r2, r1, r3])
        // 默认按本轮能耗降序排序，同时保留 1h 能耗与实时功耗排序。
        #expect(EnergyOrder().column == .cycle)
        #expect(snap.topEnergyCycle.map(\.id.pid) == [10, 20])
        #expect(snap.topEnergy.map(\.id.pid) == [20, 10])
        let instantOnlySnap = Snapshot(rows: [
            ProcessRow(id: ProcessID(pid: 1, start: 1), name: "Low", cpu: 1, memory: 1, energyWatts: 0.2),
            ProcessRow(id: ProcessID(pid: 2, start: 1), name: "High", cpu: 5, memory: 1, energyWatts: 2.2),
        ])
        #expect(instantOnlySnap.topEnergy.map(\.id.pid) == [2, 1])
        #expect(instantOnlySnap.topEnergyCycle.map(\.id.pid) == [2, 1])
        #expect(snap.filteredEnergy(query: "alp", order: EnergyOrder()).map(\.id.pid) == [10])
        #expect(snap.filteredEnergy(query: "", order: EnergyOrder()).map(\.id.pid) == [10, 20, 30])
        #expect(
            snap.filteredEnergy(query: "", order: EnergyOrder(column: .energy1h, ascending: false)).map(\.id.pid)
                == [20, 10, 30])
        #expect(
            snap.filteredEnergy(query: "", order: EnergyOrder(column: .energy, ascending: false)).map(\.id.pid)
                == [10, 20, 30])
        #expect(
            snap.filteredEnergy(query: "", order: EnergyOrder(column: .wakeups, ascending: false)).map(\.id.pid)
                == [20, 10, 30])
        #expect(
            snap.filteredEnergy(query: "", order: EnergyOrder(column: .cpu, ascending: false)).map(\.id.pid) == [
                20, 10, 30,
            ])
        #expect(
            snap.filteredEnergy(query: "", order: EnergyOrder(column: .name, ascending: true)).map(\.id.pid) == [
                10, 20, 30,
            ])
        #expect(
            snap.filteredEnergy(query: "", order: EnergyOrder(column: .pid, ascending: true)).map(\.id.pid) == [
                10, 20, 30,
            ])

        // EnergyWindowTracker：冷启动首帧、窗口内新进程全额统计、跨 1 小时边界线性插值与退出进程清理。
        var tracker = EnergyWindowTracker(windowSeconds: 3_600, checkpointInterval: 30)
        let t0 = Date(timeIntervalSince1970: 100_000)
        let oldProc = ProcessID(pid: 100, start: Int64((t0.timeIntervalSince1970 - 7_200) * 1_000_000))
        let freshProc = ProcessID(pid: 101, start: Int64((t0.timeIntervalSince1970 + 10) * 1_000_000))
        let firstMap = tracker.record(samples: [(oldProc, 10_000_000_000)], now: t0)
        #expect(firstMap[oldProc] == nil)
        #expect(tracker.observedWindowSeconds(at: t0) == 0)

        // 30 秒后老进程消耗 15 J，新进程在窗口期内诞生自启动消耗 8 J。
        let secondMap = tracker.record(
            samples: [(oldProc, 25_000_000_000), (freshProc, 8_000_000_000)],
            now: t0.addingTimeInterval(30)
        )
        #expect(secondMap[oldProc] == 15.0)
        #expect(secondMap[freshProc] == 8.0)
        #expect(tracker.observedWindowSeconds(at: t0.addingTimeInterval(30)) == 30)

        // 跨越 1 小时边界（t0 + 3615s，位于 t0 和 t0+30 的中点，插值基线应为 17.5e9 nJ）。
        let crossMap = tracker.record(
            samples: [(oldProc, 117_500_000_000)],
            now: t0.addingTimeInterval(3_615)
        )
        let oldCrossJ = try #require(crossMap[oldProc])
        #expect(abs(oldCrossJ - 100.0) < 0.01)
        #expect(crossMap[freshProc] == nil)
        #expect(tracker.observedWindowSeconds(at: t0.addingTimeInterval(3_615)) == 3_600)
        tracker.reset()
        #expect(tracker.observedWindowSeconds(at: t0.addingTimeInterval(3_700)) == 0)

        // 注入假能量读数验证 SystemSampler 在两帧间算出当前进程真实瞬时功耗、1h 累计能耗与可执行路径。
        struct StaticEnergyReader: SystemEnergyReadingProvider {
            func read() -> SystemEnergyReading {
                SystemEnergyReading.compose(
                    smcSystemWatts: 11.5, smcAdapterWatts: 18.0, battery: nil,
                    thermalState: .nominal, isLowPowerModeEnabled: false)
            }
        }
        let sampler = SystemSampler(energyReader: StaticEnergyReader())
        _ = await sampler.status(reset: true)
        let s1 = await sampler.sample(reset: true)
        #expect(s1.energy?.systemPowerWatts == 11.5)
        try await Task.sleep(for: .milliseconds(300))
        let s2 = await sampler.sample(reset: false)
        let selfRow = try #require(s2.rows.first { $0.id.pid == getpid() })
        #expect(selfRow.energyWatts != nil)
        #expect(selfRow.energy1hJoules != nil)
        #expect(selfRow.energyCycleJoules != nil)
        #expect(selfRow.idleWakeupsPerSecond != nil)
        #expect(selfRow.executablePath != nil)
        #expect(s2.energyWindowSeconds > 0)
        #expect(s2.energyCycleSummary != nil)

        // 能耗色板（含 1h 与本轮自适应热度色）、守护色与动态量程曲线。
        #expect(LoadLevel.forProcessEnergy(nil) == .normal)
        #expect(LoadLevel.forProcessEnergy(0.2) == .normal)
        #expect(LoadLevel.forProcessEnergy(1.5) == .elevated)
        #expect(LoadLevel.forProcessEnergy(5.0) == .critical)
        #expect(LoadLevel.forProcessEnergy1h(nil) == .normal)
        #expect(LoadLevel.forProcessEnergy1h(100) == .normal)
        #expect(LoadLevel.forProcessEnergy1h(1_000) == .elevated)
        #expect(LoadLevel.forProcessEnergy1h(4_000) == .critical)
        #expect(LoadLevel.forProcessEnergyCycle(nil, activeSeconds: 7_200) == .normal)
        #expect(LoadLevel.forProcessEnergyCycle(1_000, activeSeconds: 14_400) == .normal)
        #expect(LoadLevel.forProcessEnergyCycle(3_200, activeSeconds: 14_400) == .elevated)
        #expect(LoadLevel.forProcessEnergyCycle(15_000, activeSeconds: 14_400) == .critical)
        for scheme in [ColorScheme.light, .dark] {
            for level in [LoadLevel.normal, .elevated, .critical] {
                _ = Theme.energyAccent(level: level, scheme: scheme)
            }
            _ = Theme.watchdogAccent(for: scheme)
            #expect(Theme.processEnergyAccent(for: nil, scheme: scheme) == nil)
            #expect(Theme.processEnergyAccent(for: 0.01, scheme: scheme) == nil)
            #expect(Theme.processEnergyAccent(for: 0.5, scheme: scheme) != nil)
            #expect(Theme.processEnergyAccent(for: 2.0, scheme: scheme) != nil)
            #expect(Theme.processEnergyAccent(for: 5.0, scheme: scheme) != nil)
            #expect(Theme.processEnergy1hAccent(for: nil, scheme: scheme) == nil)
            #expect(Theme.processEnergy1hAccent(for: 10, scheme: scheme) == nil)
            #expect(Theme.processEnergy1hAccent(for: 100, scheme: scheme) != nil)
            #expect(Theme.processEnergy1hAccent(for: 1_000, scheme: scheme) != nil)
            #expect(Theme.processEnergy1hAccent(for: 4_000, scheme: scheme) != nil)
            #expect(Theme.processEnergyCycleAccent(for: nil, activeSeconds: 7_200, scheme: scheme) == nil)
            #expect(Theme.processEnergyCycleAccent(for: 50, activeSeconds: 7_200, scheme: scheme) == nil)
            #expect(Theme.processEnergyCycleAccent(for: 500, activeSeconds: 7_200, scheme: scheme) != nil)
            #expect(Theme.processEnergyCycleAccent(for: 2_000, activeSeconds: 7_200, scheme: scheme) != nil)
            #expect(Theme.processEnergyCycleAccent(for: 8_000, activeSeconds: 7_200, scheme: scheme) != nil)
        }
        #expect(Theme.processEnergyNSColor(for: nil) == nil)
        #expect(Theme.processEnergyNSColor(for: 0.01) == nil)
        #expect(Theme.processEnergyNSColor(for: 0.5) == NSColor.systemGreen)
        #expect(Theme.processEnergyNSColor(for: 2.0) == NSColor.systemOrange)
        #expect(Theme.processEnergyNSColor(for: 5.0) == NSColor.systemRed)
        #expect(Theme.processEnergy1hNSColor(for: nil) == nil)
        #expect(Theme.processEnergy1hNSColor(for: 10) == nil)
        #expect(Theme.processEnergy1hNSColor(for: 100) == NSColor.systemGreen)
        #expect(Theme.processEnergy1hNSColor(for: 1_000) == NSColor.systemOrange)
        #expect(Theme.processEnergy1hNSColor(for: 4_000) == NSColor.systemRed)
        #expect(Theme.processEnergyCycleNSColor(for: nil, activeSeconds: 7_200) == nil)
        #expect(Theme.processEnergyCycleNSColor(for: 50, activeSeconds: 7_200) == nil)
        #expect(Theme.processEnergyCycleNSColor(for: 500, activeSeconds: 7_200) == NSColor.systemGreen)
        #expect(Theme.processEnergyCycleNSColor(for: 2_000, activeSeconds: 7_200) == NSColor.systemOrange)
        #expect(Theme.processEnergyCycleNSColor(for: 8_000, activeSeconds: 7_200) == NSColor.systemRed)

        let now = Date(timeIntervalSince1970: 2000)
        let scaled = SparklineMath.scaledPoints(
            from: [
                CPUPoint(date: now.addingTimeInterval(-30), value: 0),
                CPUPoint(date: now, value: 40),
            ],
            in: CGSize(width: 120, height: 40),
            maxValue: 40,
            insetX: 6,
            insetY: 4
        )
        #expect(scaled.count == 2)
        #expect(scaled[0].y == 36)
        #expect(scaled[1].y == 4)
        #expect(SparklineMath.scaledPoints(from: [], in: CGSize(width: 120, height: 40), maxValue: 0).isEmpty)
    }

    @MainActor @Test func monitorTracksEnergyHistoryAndLocatePreferEnergy() {
        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        let now = Date()
        let energy10 = SystemEnergyReading.compose(
            smcSystemWatts: 10.0, smcAdapterWatts: nil, battery: nil,
            thermalState: .nominal, isLowPowerModeEnabled: false)
        for i in 0...62 {
            monitor.apply(Snapshot(timestamp: now.addingTimeInterval(Double(i)), cpu: 20, energy: energy10))
        }
        #expect(monitor.energyHistory.count == 61)
        monitor.apply(Snapshot(timestamp: now.addingTimeInterval(90), cpu: 20, energy: energy10))
        #expect(monitor.energyHistory.count == 1)

        let target = ProcessRow(
            id: ProcessID(pid: 3333, start: 7), name: "Energetic", cpu: 15, memory: 1000, energyWatts: 3.1)
        monitor.apply(Snapshot(timestamp: now.addingTimeInterval(92), cpu: 20, energy: energy10, rows: [target]))
        monitor.selectSection(.energy)
        #expect(monitor.section == .energy && monitor.section.supportsProcessSelection)
        monitor.selectSection(.watchdog)
        #expect(monitor.section == .watchdog && !monitor.section.supportsProcessSelection)
        monitor.locate(target, preferEnergy: true)
        #expect(monitor.section == .energy)
        #expect(monitor.energyOrder.column == .cycle)
        #expect(monitor.selection == target.id)
        monitor.locate(target, preferEnergy: true, energyColumn: .energy1h)
        #expect(monitor.energyOrder.column == .energy1h)
    }

    @Test func energyCycleTrackerHandlesBatteryCarryoverAdaptiveBudgetAndSleep() throws {
        // 1) 电池满电容量计算与短时长格式化边界。
        let bat60Wh = BatteryTelemetry(
            levelPercent: 80, isCharging: false, externalConnected: false,
            adapterWatts: nil, adapterName: nil, systemPowerInWatts: nil,
            batteryPowerWatts: -12.0, systemLoadWatts: 12.0, timeRemainingMinutes: 240,
            cycleCount: 30, healthPercent: 98,
            rawCurrentCapacityMAh: 4_000, nominalMaxCapacityMAh: 5_000, voltageMV: 12_000)
        #expect(bat60Wh.fullChargeWattHours == 60.0)
        let outOfRangeBat = BatteryTelemetry(
            levelPercent: 80, isCharging: false, externalConnected: false,
            adapterWatts: nil, adapterName: nil, systemPowerInWatts: nil,
            batteryPowerWatts: nil, systemLoadWatts: nil, timeRemainingMinutes: nil,
            cycleCount: nil, healthPercent: nil,
            rawCurrentCapacityMAh: 100, nominalMaxCapacityMAh: 500, voltageMV: 10_000)
        #expect(outOfRangeBat.fullChargeWattHours == nil)
        #expect(EnergyFormat.shortDuration(20) == "<1m")
        #expect(EnergyFormat.shortDuration(1_680) == "28m")
        #expect(EnergyFormat.shortDuration(7_200) == "2h")
        #expect(EnergyFormat.shortDuration(11_700) == "3h 15m")

        func makeReading(
            watts: Double?,
            external: Bool?,
            level: Int = 80,
            isCharging: Bool = false,
            maxMAh: Int = 5_000
        ) -> SystemEnergyReading {
            let battery: BatteryTelemetry? = external.map { ext in
                BatteryTelemetry(
                    levelPercent: level, isCharging: isCharging, externalConnected: ext,
                    adapterWatts: ext ? 67 : nil, adapterName: nil,
                    systemPowerInWatts: ext ? watts : nil,
                    batteryPowerWatts: ext ? nil : watts.map { -$0 },
                    systemLoadWatts: watts, timeRemainingMinutes: nil,
                    cycleCount: 50, healthPercent: 98,
                    rawCurrentCapacityMAh: maxMAh * level / 100,
                    nominalMaxCapacityMAh: maxMAh, voltageMV: 12_000)
            }
            return SystemEnergyReading.compose(
                smcSystemWatts: watts, smcAdapterWatts: nil, battery: battery,
                thermalState: .nominal, isLowPowerModeEnabled: false)
        }

        // 2) 工况一（电池模式）+ 短时插电误碰续接 + 合盖休眠不断档 + 工况二（刚插电回溯保护）。
        var tracker = EnergyCycleTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let oldProc = ProcessID(pid: 10, start: Int64((t0.timeIntervalSince1970 - 3_600) * 1_000_000))
        let freshProc = ProcessID(pid: 20, start: Int64((t0.timeIntervalSince1970 + 720) * 1_000_000))

        // 初始插电 10 分钟
        _ = tracker.record(
            samples: [(oldProc, 100_000_000_000)],
            energy: makeReading(watts: 15, external: true, level: 100),
            now: t0
        )
        let pluggedWarm = tracker.record(
            samples: [(oldProc, 109_000_000_000)],
            energy: makeReading(watts: 15, external: true, level: 100),
            now: t0.addingTimeInterval(600)
        )
        // 连续推进 10 分钟（> 5m sleep gap 不应计为连续，故用 120s 步进）
        #expect(pluggedWarm.summary.mode == .pluggedActiveFallback)

        // t1 = t0 + 600s 拔掉电源（电量 100%）
        let tUnplug = t0.addingTimeInterval(660)
        let unplugFrame = tracker.record(
            samples: [(oldProc, 110_000_000_000)],
            energy: makeReading(watts: 18, external: false, level: 100),
            now: tUnplug
        )
        #expect(unplugFrame.summary.mode == .onBattery)
        #expect(unplugFrame.joules[oldProc] == nil)
        #expect(unplugFrame.summary.compactBadge.contains("拔电"))
        #expect(unplugFrame.summary.footerDescription.contains("拔电以来"))
        #expect(unplugFrame.summary.columnTooltip.contains("电池供电"))

        // 拔电后连续运行 3 小时（每 2 分钟打点），电量从 100% 掉到 12%，中间模拟 30 秒插电误碰与 1 小时合盖休眠。
        var curTime = tUnplug
        var oldNJ: UInt64 = 110_000_000_000
        for step in 1...45 {
            curTime = curTime.addingTimeInterval(120)
            oldNJ += 2_000_000_000  // 每 2 分钟 2 J
            let lvl = max(12, 100 - step)
            _ = tracker.record(
                samples: [(oldProc, oldNJ), (freshProc, 5_000_000_000)],
                energy: makeReading(watts: 20, external: false, level: lvl),
                now: curTime
            )
        }
        // 短时插电误碰 30 秒后重新拔电：应平滑延续原电池周期，不丢失已记录掉电和基线。
        curTime = curTime.addingTimeInterval(30)
        _ = tracker.record(
            samples: [(oldProc, oldNJ), (freshProc, 5_000_000_000)],
            energy: makeReading(watts: 20, external: true, level: 55, isCharging: true),
            now: curTime
        )
        curTime = curTime.addingTimeInterval(30)
        let resumedBat = tracker.record(
            samples: [(oldProc, oldNJ + 1_000_000_000), (freshProc, 5_000_000_000)],
            energy: makeReading(watts: 20, external: false, level: 54),
            now: curTime
        )
        oldNJ += 1_000_000_000
        #expect(resumedBat.summary.mode == .onBattery)
        #expect(resumedBat.summary.batteryDropPercent == 46)
        #expect(abs((resumedBat.joules[oldProc] ?? 0) - 91.0) < 0.01)

        // 合盖休眠 1 小时：不清空拔电基线快照，也不把休眠计入活跃放电时长。
        tracker.handleSleepInterruption()
        curTime = curTime.addingTimeInterval(3_600)
        let afterWake = tracker.record(
            samples: [(oldProc, oldNJ + 4_000_000_000), (freshProc, 9_000_000_000)],
            energy: makeReading(watts: 20, external: false, level: 12),
            now: curTime
        )
        oldNJ += 4_000_000_000
        #expect(afterWake.summary.mode == .onBattery)
        #expect(afterWake.summary.batteryDropPercent == 88)
        #expect(abs((afterWake.joules[oldProc] ?? 0) - 95.0) < 0.01)
        #expect(abs((afterWake.joules[freshProc] ?? 0) - 9.0) < 0.01)
        #expect(afterWake.summary.footerDescription.contains("掉电 88%"))

        // 此时插上充电器（刚结束高掉电周期）：进入回溯保护期 .recentBatteryCarryover！
        let tPlugBack = curTime.addingTimeInterval(120)
        oldNJ += 5_000_000_000
        let carryoverStart = tracker.record(
            samples: [(oldProc, oldNJ), (freshProc, 10_000_000_000)],
            energy: makeReading(watts: 18, external: true, level: 15, isCharging: true),
            now: tPlugBack
        )
        #expect(carryoverStart.summary.mode == .recentBatteryCarryover)
        #expect(carryoverStart.summary.batteryDropPercent == 88)
        #expect(abs((carryoverStart.joules[oldProc] ?? 0) - 100.0) < 0.01)
        #expect(carryoverStart.summary.compactBadge.contains("上轮拔电"))
        #expect(carryoverStart.summary.footerDescription.contains("曾掉电 88%"))
        #expect(carryoverStart.summary.columnTooltip.contains("上轮拔电"))

        // 插电 2.5 小时但电量仅 75%（< 90% 且 < 3h）：仍在回溯保护期。
        var plugTime = tPlugBack
        for _ in 1...75 {
            plugTime = plugTime.addingTimeInterval(120)
            oldNJ += 1_000_000_000
            _ = tracker.record(
                samples: [(oldProc, oldNJ)],
                energy: makeReading(watts: 17, external: true, level: 75, isCharging: true),
                now: plugTime
            )
        }
        let stillCarryover = tracker.record(
            samples: [(oldProc, oldNJ)],
            energy: makeReading(watts: 17, external: true, level: 75, isCharging: true),
            now: plugTime.addingTimeInterval(60)
        )
        #expect(stillCarryover.summary.mode == .recentBatteryCarryover)

        // 电量充到 92% 且插电已满 2h+：自动退出保护期，切入工况三 .pluggedAdaptive（等效满电动态窗）。
        let exitedCarryover = tracker.record(
            samples: [(oldProc, oldNJ)],
            energy: makeReading(watts: 17, external: true, level: 92, isCharging: false),
            now: plugTime.addingTimeInterval(120)
        )
        #expect(exitedCarryover.summary.mode == .pluggedAdaptive)

        // 3) 工况三（插电等效满电动态窗）：验证高负载收紧、极高负载夹紧 2h、低负载夹紧 10h。
        // 60 Wh 电池 * 0.85 = 51 Wh 预算：
        // 3a. 持续 17 W：51 / 17 = 3.0 小时。
        var adaptiveTracker = EnergyCycleTracker()
        let a0 = Date(timeIntervalSince1970: 2_000_000)
        let worker = ProcessID(pid: 55, start: Int64((a0.timeIntervalSince1970 - 36_000) * 1_000_000))
        var aNow = a0
        var workerNJ: UInt64 = 0
        _ = adaptiveTracker.record(
            samples: [(worker, workerNJ)],
            energy: makeReading(watts: 17, external: true, level: 100),
            now: aNow
        )
        // 推进 5 小时（150 步 × 2 分钟），每分钟消耗 1 J（每小时 60 J）
        var lastAdaptive = adaptiveTracker.record(
            samples: [(worker, workerNJ)],
            energy: makeReading(watts: 17, external: true, level: 100),
            now: aNow
        )
        for _ in 1...150 {
            aNow = aNow.addingTimeInterval(120)
            workerNJ += 2_000_000_000
            lastAdaptive = adaptiveTracker.record(
                samples: [(worker, workerNJ)],
                energy: makeReading(watts: 17, external: true, level: 100),
                now: aNow
            )
        }
        #expect(lastAdaptive.summary.mode == .pluggedAdaptive)
        #expect(!lastAdaptive.summary.isWarmingUp)
        #expect(abs(lastAdaptive.summary.activeSeconds - 3 * 3_600) < 120)
        #expect(abs((lastAdaptive.joules[worker] ?? 0) - 180.0) < 3.0)
        #expect(lastAdaptive.summary.compactBadge.contains("近 3h"))
        #expect(lastAdaptive.summary.footerDescription.contains("等效满电动态窗"))
        #expect(lastAdaptive.summary.columnTooltip.contains("51 Wh"))

        // 3b. 极高负载（45 W）：不到 2 小时就耗完 51 Wh，必须夹紧到最小 2 小时活跃窗。
        var hotTracker = EnergyCycleTracker()
        var hNow = a0
        var hNJ: UInt64 = 0
        _ = hotTracker.record(
            samples: [(worker, hNJ)], energy: makeReading(watts: 45, external: true, level: 100), now: hNow)
        var hotResult = hotTracker.record(
            samples: [(worker, hNJ)], energy: makeReading(watts: 45, external: true, level: 100), now: hNow)
        for _ in 1...90 {
            hNow = hNow.addingTimeInterval(120)
            hNJ += 2_000_000_000
            hotResult = hotTracker.record(
                samples: [(worker, hNJ)], energy: makeReading(watts: 45, external: true, level: 100), now: hNow)
        }
        #expect(hotResult.summary.mode == .pluggedAdaptive && !hotResult.summary.isWarmingUp)
        #expect(abs(hotResult.summary.activeSeconds - 2 * 3_600) < 120)

        // 3c. 极低负载（3 W）：推进 11 小时仅消耗 33 Wh < 51 Wh，必须夹紧到最大 10 小时活跃窗。
        var idleTracker = EnergyCycleTracker()
        var iNow = a0
        var iNJ: UInt64 = 0
        _ = idleTracker.record(
            samples: [(worker, iNJ)], energy: makeReading(watts: 3, external: true, level: 100), now: iNow)
        var idleResult = idleTracker.record(
            samples: [(worker, iNJ)], energy: makeReading(watts: 3, external: true, level: 100), now: iNow)
        for _ in 1...330 {
            iNow = iNow.addingTimeInterval(120)
            iNJ += 1_000_000_000
            idleResult = idleTracker.record(
                samples: [(worker, iNJ)], energy: makeReading(watts: 3, external: true, level: 100), now: iNow)
        }
        #expect(idleResult.summary.mode == .pluggedAdaptive && !idleResult.summary.isWarmingUp)
        #expect(abs(idleResult.summary.activeSeconds - 10 * 3_600) < 120)

        // 4) 台式 Mac（无电池）：进入 .pluggedActiveFallback，预热后稳定在 6h 活跃使用（剔除休眠）。
        var desktopTracker = EnergyCycleTracker()
        var dNow = a0
        var dNJ: UInt64 = 0
        _ = desktopTracker.record(
            samples: [(worker, dNJ)], energy: makeReading(watts: 25, external: nil), now: dNow)
        dNow = dNow.addingTimeInterval(120)
        dNJ += 2_000_000_000
        let desktopWarm = desktopTracker.record(
            samples: [(worker, dNJ)], energy: makeReading(watts: 25, external: nil), now: dNow)
        #expect(desktopWarm.summary.mode == .pluggedActiveFallback && desktopWarm.summary.isWarmingUp)
        #expect(desktopWarm.summary.compactBadge.contains("已采"))
        #expect(desktopWarm.summary.columnTooltip.contains("6h"))

        // 推进 7 小时活跃（中间含 2 小时休眠断层）
        for step in 1...210 {
            if step == 100 {
                desktopTracker.handleSleepInterruption()
                dNow = dNow.addingTimeInterval(7_200)
            } else {
                dNow = dNow.addingTimeInterval(120)
            }
            dNJ += 2_000_000_000
            _ = desktopTracker.record(
                samples: [(worker, dNJ)], energy: makeReading(watts: 25, external: nil), now: dNow)
        }
        let desktopSteady = desktopTracker.record(
            samples: [(worker, dNJ)], energy: makeReading(watts: 25, external: nil), now: dNow)
        #expect(desktopSteady.summary.mode == .pluggedActiveFallback && !desktopSteady.summary.isWarmingUp)
        #expect(abs(desktopSteady.summary.activeSeconds - 6 * 3_600) < 180)
        #expect(desktopSteady.summary.footerDescription.contains("活跃使用"))

        desktopTracker.reset()
        #expect(desktopTracker.startedAt == nil)
    }

    // MARK: - CPU 守护引擎、匹配、重启、自定义命令、熔断与通知

    @Test func watchdogRuleSanitizationDraftsAndMatching() throws {
        var dirty = CPUWatchdogRule(
            name: "   ",
            targetKind: .application,
            bundleIdentifier: "  com.demo.app  ",
            appBundlePath: "/Applications/Demo.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper",
            executablePath: "  ",
            processNameHint: "Demo",
            cpuThreshold: 1,
            consecutiveChecks: 0,
            checkIntervalSeconds: 0,
            gracefulTimeoutSeconds: 99,
            cooldownSeconds: 2,
            maxRestartsPerWindow: 99,
            customRestartCommand: "   "
        )
        let clean = dirty.sanitized()
        #expect(clean.name == "Demo")
        #expect(clean.bundleIdentifier == "com.demo.app")
        #expect(clean.appBundlePath == "/Applications/Demo.app")
        #expect(clean.executablePath == nil)
        #expect(clean.cpuThreshold == 10)
        #expect(clean.consecutiveChecks == 1)
        #expect(clean.checkIntervalSeconds == 2)
        #expect(clean.gracefulTimeoutSeconds == 60)
        #expect(clean.cooldownSeconds == 10)
        #expect(clean.maxRestartsPerWindow == 20)
        #expect(clean.trimmedCustomRestartCommand == nil)
        #expect(clean.canAutoRestart)
        #expect(clean.restartHint.contains("Demo.app"))
        #expect(!clean.conditionSummary.isEmpty && !clean.targetSummary.isEmpty)

        // 默认节拍应为保守长周期：每 1 分钟检测一次，连续 30 次（约 30 分钟）。
        let defaultRule = CPUWatchdogRule(name: "LongRun")
        #expect(defaultRule.checkIntervalSeconds == 60)
        #expect(defaultRule.consecutiveChecks == 30)
        #expect(defaultRule.intervalDisplayText == "1 分钟")
        #expect(defaultRule.triggerDurationText == "30 分钟")
        #expect(defaultRule.conditionSummary.contains("每 1 分钟"))
        #expect(defaultRule.conditionSummary.contains("约 30 分钟"))
        #expect(CPUWatchdogRule.formatInterval(45) == "45 秒")
        #expect(CPUWatchdogRule.formatDuration(45) == "45 秒")
        #expect(CPUWatchdogRule.formatDuration(90) == "1 分 30 秒")
        #expect(CPUWatchdogRule.formatDuration(3_600) == "1 小时")
        #expect(CPUWatchdogRule.formatDuration(5_400) == "1 小时 30 分钟")

        // 命令行规则默认不可自动重启，直到填写自定义重启命令。
        var cliRule = CPUWatchdogRule(
            name: "Worker", targetKind: .executable, executablePath: "/usr/local/bin/worker",
            action: .killAndRestart)
        #expect(!cliRule.canAutoRestart)
        #expect(cliRule.restartHint.contains("自定义重启命令"))
        #expect(cliRule.targetSummary == "/usr/local/bin/worker")
        cliRule.customRestartCommand = "/usr/local/bin/worker --daemon"
        #expect(cliRule.canAutoRestart)
        #expect(cliRule.restartHint.contains("--daemon"))
        let hintOnly = CPUWatchdogRule(
            name: "Hint", targetKind: .executable, executablePath: nil, processNameHint: "myproc")
        #expect(hintOnly.targetSummary == "myproc")

        // 应用规则兜底通过 executablePath 匹配与不匹配场景。
        let exeFallbackApp = CPUWatchdogRule(
            name: "AppExe", targetKind: .application, appBundlePath: nil,
            executablePath: "/opt/custom/appbin")
        let exeMatchSample = WatchdogProcessSample(
            id: ProcessID(pid: 1210, start: 1), name: "appbin", cpu: 80,
            executablePath: "/opt/custom/appbin", appBundlePath: "/Applications/Fake.app")
        let exeMissSample = WatchdogProcessSample(
            id: ProcessID(pid: 1211, start: 1), name: "other", cpu: 80, executablePath: "/opt/other")
        let engineCheck = CPUWatchdogEngine(currentPID: 999)
        #expect(engineCheck.matches(rule: exeFallbackApp, sample: exeMatchSample))
        #expect(!engineCheck.matches(rule: exeFallbackApp, sample: exeMissSample))

        // Draft helpers from ProcessDetail & .app URL.
        let appDetail = ProcessDetail(
            pid: 500, name: "Demo Helper",
            executablePath: "/Applications/Demo.app/Contents/MacOS/Demo Helper",
            revealPath: "/Applications/Demo.app", commandLine: nil, parentPID: 1, parentName: nil,
            userName: "test", architecture: "Apple Silicon", startedAt: nil, startMicros: 1,
            threadCount: 2, cpuTimeSeconds: 10, diskReadBytes: 0, diskWriteBytes: 0,
            energyJoules: 12, idleWakeups: 5, bundleIdentifier: "com.demo.app",
            appBundlePath: "/Applications/Demo.app", permissionLimited: false,
            canTerminate: true, terminationBlockReason: nil
        )
        let appDraft = CPUWatchdogRule.draft(from: appDetail)
        #expect(appDraft.targetKind == .application && appDraft.appBundlePath == "/Applications/Demo.app")
        #expect(appDraft.action == .killAndRestart)

        let cliDetail = ProcessDetail(
            pid: 501, name: "python3", executablePath: "/usr/bin/python3", revealPath: "/usr/bin/python3",
            commandLine: nil, parentPID: 1, parentName: nil, userName: "test", architecture: nil,
            startedAt: nil, startMicros: 1, threadCount: 1, cpuTimeSeconds: 1, diskReadBytes: 0,
            diskWriteBytes: 0, energyJoules: nil, idleWakeups: nil, bundleIdentifier: nil,
            appBundlePath: nil, permissionLimited: false, canTerminate: true, terminationBlockReason: nil
        )
        let cliDraft = CPUWatchdogRule.draft(from: cliDetail)
        #expect(cliDraft.targetKind == .executable && cliDraft.action == .terminateGracefulThenForce)

        let urlDraft = CPUWatchdogRule.draft(
            fromAppURL: URL(fileURLWithPath: "/System/Applications/Calculator.app"))
        #expect(
            urlDraft.targetKind == .application && urlDraft.appBundlePath == "/System/Applications/Calculator.app")

        // 枚举标签覆盖。
        #expect(WatchdogTargetKind.allCases.allSatisfy { !$0.label.isEmpty })
        #expect(WatchdogAggregationMode.allCases.allSatisfy { !$0.label.isEmpty && !$0.shortLabel.isEmpty })
        #expect(
            WatchdogAction.allCases.allSatisfy {
                !$0.label.isEmpty && !$0.shortLabel.isEmpty && !$0.symbol.isEmpty
            })
        #expect(
            [WatchdogEvent.Outcome.succeeded, .notified, .circuitBroken, .failed].allSatisfy { !$0.label.isEmpty })
        #expect(
            [NotificationPermissionStatus.notDetermined, .authorized, .denied, .unavailableInUnbundledRun]
                .allSatisfy { !$0.label.isEmpty })

        // 匹配逻辑：硬保护 PID <= 1 与自身 PID；.app 规则同时覆盖内部 Helper。
        let engine = CPUWatchdogEngine(currentPID: 999)
        let selfSample = WatchdogProcessSample(
            id: ProcessID(pid: 999, start: 1), name: "MacTask", cpu: 200,
            executablePath: "/Applications/Demo.app/Contents/MacOS/Demo")
        let initSample = WatchdogProcessSample(
            id: ProcessID(pid: 1, start: 1), name: "launchd", cpu: 200,
            executablePath: "/Applications/Demo.app/Contents/MacOS/Demo")
        let helperSample = WatchdogProcessSample(
            id: ProcessID(pid: 1200, start: 1), name: "Demo Helper", cpu: 150,
            executablePath: "/Applications/Demo.app/Contents/Frameworks/Demo Helper.app/Contents/MacOS/Demo Helper"
        )
        let bidSample = WatchdogProcessSample(
            id: ProcessID(pid: 1201, start: 1), name: "Other", cpu: 50,
            executablePath: "/tmp/other", appBundlePath: nil, bundleIdentifier: "com.demo.app")
        #expect(!engine.matches(rule: clean, sample: selfSample))
        #expect(!engine.matches(rule: clean, sample: initSample))
        #expect(engine.matches(rule: clean, sample: helperSample))
        #expect(engine.matches(rule: clean, sample: bidSample))

        let cliSample = WatchdogProcessSample(
            id: ProcessID(pid: 1300, start: 1), name: "worker", cpu: 110, executablePath: "/usr/local/bin/worker")
        let otherCliSample = WatchdogProcessSample(
            id: ProcessID(pid: 1301, start: 1), name: "worker", cpu: 110, executablePath: "/tmp/worker")
        #expect(engine.matches(rule: cliRule, sample: cliSample))
        #expect(!engine.matches(rule: cliRule, sample: otherCliSample))
        dirty.executablePath = nil
        dirty.targetKind = .executable
        dirty.processNameHint = "worker"
        #expect(engine.matches(rule: dirty, sample: otherCliSample))

        // 候选进程列表稳定排序（不随 CPU 动态跳动）、多进程 .app 合并代表主进程与过滤边界。
        let frameA = [
            ProcessRow(
                id: ProcessID(pid: 500, start: 1), name: "XTerminal Helper (Renderer)", cpu: 88.5, memory: 100,
                executablePath: "/Applications/XTerminal.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"),
            ProcessRow(
                id: ProcessID(pid: 120, start: 1), name: "XTerminal", cpu: 1.2, memory: 100,
                executablePath: "/Applications/XTerminal.app/Contents/MacOS/XTerminal"),
            ProcessRow(
                id: ProcessID(pid: 200, start: 1), name: "Activity Monitor", cpu: 2.0, memory: 100,
                executablePath:
                    "/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor"),
            ProcessRow(
                id: ProcessID(pid: 300, start: 1), name: "node", cpu: 45.0, memory: 100,
                executablePath: "/opt/homebrew/bin/node"),
            ProcessRow(
                id: ProcessID(pid: 999, start: 1), name: "MacTask", cpu: 99.0, memory: 100,
                executablePath: "/Applications/MacTask.app/Contents/MacOS/MacTask"),
            ProcessRow(
                id: ProcessID(pid: 400, start: 1), name: "rootd", cpu: 50.0, memory: 100,
                executablePath: "/usr/sbin/rootd"),
        ]
        // 第二帧 CPU 排名彻底颠倒，验证排序仍严格保持字母顺序稳定不变。
        let frameB = [
            ProcessRow(
                id: ProcessID(pid: 500, start: 1), name: "XTerminal Helper (Renderer)", cpu: 0.5, memory: 100,
                executablePath: "/Applications/XTerminal.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"),
            ProcessRow(
                id: ProcessID(pid: 120, start: 1), name: "XTerminal", cpu: 0.1, memory: 100,
                executablePath: "/Applications/XTerminal.app/Contents/MacOS/XTerminal"),
            ProcessRow(
                id: ProcessID(pid: 200, start: 1), name: "Activity Monitor", cpu: 95.0, memory: 100,
                executablePath:
                    "/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor"),
            ProcessRow(
                id: ProcessID(pid: 300, start: 1), name: "node", cpu: 1.0, memory: 100,
                executablePath: "/opt/homebrew/bin/node"),
        ]
        let listA = WatchdogPickerCandidate.build(
            from: frameA, query: "", currentPID: 999, isEligible: { $0 != 400 })
        let listB = WatchdogPickerCandidate.build(
            from: frameB, query: "", currentPID: 999, isEligible: { $0 != 400 })
        #expect(listA.map(\.displayName) == ["Activity Monitor", "node", "XTerminal"])
        #expect(listB.map(\.displayName) == ["Activity Monitor", "node", "XTerminal"])
        let xtermA = try #require(listA.first { $0.displayName == "XTerminal" })
        #expect(xtermA.processCount == 2)
        #expect(xtermA.representativeRow.id.pid == 120)
        #expect(xtermA.peakCPU == 88.5)
        let xtermB = try #require(listB.first { $0.displayName == "XTerminal" })
        #expect(xtermB.peakCPU == 0.5)

        // 支持按名称、PID 与路径关键词筛选。
        let byPID = WatchdogPickerCandidate.build(
            from: frameA, query: "500", currentPID: 999, isEligible: { $0 != 400 })
        #expect(byPID.map(\.displayName) == ["XTerminal"])
        let byPath = WatchdogPickerCandidate.build(
            from: frameA, query: "homebrew", currentPID: 999, isEligible: { $0 != 400 })
        #expect(byPath.map(\.displayName) == ["node"])
    }

    @Test func watchdogEngineSingleCombinedIntervalCooldownAndCircuitBreaker() throws {
        var engine = CPUWatchdogEngine(currentPID: 999)
        let baseTime = Date(timeIntervalSince1970: 10_000)

        // 1. 单进程模式：连续 3 次超标触发，中间掉下阈值重置计数；高频快照遵守 checkIntervalSeconds。
        let appRule = CPUWatchdogRule(
            name: "Chrome",
            targetKind: .application,
            appBundlePath: "/Applications/Google Chrome.app",
            cpuThreshold: 100,
            consecutiveChecks: 3,
            checkIntervalSeconds: 5,
            aggregation: .singleProcess,
            action: .killAndRestart,
            cooldownSeconds: 60,
            maxRestartsPerWindow: 2
        )
        let mainProc = WatchdogProcessSample(
            id: ProcessID(pid: 200, start: 1), name: "Google Chrome", cpu: 20,
            executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        let helperHigh = WatchdogProcessSample(
            id: ProcessID(pid: 201, start: 1), name: "Google Chrome Helper", cpu: 140,
            executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        let helperLow = WatchdogProcessSample(
            id: ProcessID(pid: 201, start: 1), name: "Google Chrome Helper", cpu: 40,
            executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")

        // t=0: 第 1 次超标。
        #expect(engine.evaluate(rules: [appRule], samples: [mainProc, helperHigh], now: baseTime).isEmpty)
        #expect(engine.runtime(for: appRule.id).consecutiveHits == 1)

        // t=2: 间隔不足 5 秒，忽略不重复累加。
        #expect(
            engine.evaluate(
                rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(2)
            ).isEmpty)
        #expect(engine.runtime(for: appRule.id).consecutiveHits == 1)

        // t=5: 回落阈值以下，连续计数归零。
        #expect(
            engine.evaluate(
                rules: [appRule], samples: [mainProc, helperLow], now: baseTime.addingTimeInterval(5)
            ).isEmpty)
        #expect(engine.runtime(for: appRule.id).consecutiveHits == 0)

        // t=10, 15, 20: 连续 3 次超标 -> 第 1 次重启触发，且目标包含主进程和 Helper 以便重启整个 .app。
        #expect(
            engine.evaluate(
                rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(10)
            ).isEmpty)
        #expect(
            engine.evaluate(
                rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(15)
            ).isEmpty)
        let firstTriggers = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(20))
        #expect(firstTriggers.count == 1)
        #expect(firstTriggers[0].kind == .execute)
        #expect(Set(firstTriggers[0].targets.map(\.id.pid)) == Set([200, 201]))

        // t=30: 处于 60 秒冷却期内，不累计也不触发。
        #expect(
            engine.evaluate(
                rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(30)
            ).isEmpty)
        #expect(engine.runtime(for: appRule.id).consecutiveHits == 0)

        // 冷却过后 (t=85, 90, 95) 触发第 2 次重启。
        _ = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(85))
        _ = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(90))
        let secondTriggers = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(95))
        #expect(secondTriggers.count == 1 && secondTriggers[0].kind == .execute)

        // 再过冷却 (t=160, 165, 170): 10 分钟内已有 2 次重启，达到 maxRestartsPerWindow=2 -> 触发熔断！
        _ = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(160))
        _ = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(165))
        let brokenTriggers = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(170))
        #expect(brokenTriggers.count == 1)
        #expect(brokenTriggers[0].kind == .tripCircuitBreaker(recentRestarts: 2))
        #expect(engine.runtime(for: appRule.id).circuitBroken)

        // 熔断后不再触发，重置熔断后恢复正常。
        #expect(
            engine.evaluate(
                rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(250)
            ).isEmpty)
        engine.resetCircuitBreaker(ruleID: appRule.id)
        #expect(!engine.runtime(for: appRule.id).circuitBroken)

        // 2. 同应用合计模式：单个进程均 < 100%，但两者相加 = 130% >= 100% 触发。
        let combinedRule = CPUWatchdogRule(
            name: "Electron Combined",
            targetKind: .application,
            appBundlePath: "/Applications/ElectronApp.app",
            cpuThreshold: 100,
            consecutiveChecks: 2,
            checkIntervalSeconds: 2,
            aggregation: .combinedApp,
            action: .terminateGracefulThenForce
        )
        let e1 = WatchdogProcessSample(
            id: ProcessID(pid: 300, start: 1), name: "ElectronApp", cpu: 65,
            executablePath: "/Applications/ElectronApp.app/Contents/MacOS/ElectronApp")
        let e2 = WatchdogProcessSample(
            id: ProcessID(pid: 301, start: 1), name: "ElectronApp Helper", cpu: 65,
            executablePath: "/Applications/ElectronApp.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        #expect(engine.evaluate(rules: [combinedRule], samples: [e1, e2], now: baseTime).isEmpty)
        let combTriggers = engine.evaluate(
            rules: [combinedRule], samples: [e1, e2], now: baseTime.addingTimeInterval(2))
        #expect(combTriggers.count == 1)
        #expect(combTriggers[0].measuredCPU == 130)
        #expect(combTriggers[0].targets.count == 2)

        // 休眠清零连续计数。
        _ = engine.evaluate(
            rules: [appRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(300))
        #expect(engine.runtime(for: appRule.id).consecutiveHits == 1)
        engine.resetConsecutiveHits()
        #expect(engine.runtime(for: appRule.id).consecutiveHits == 0)

        // 禁用规则、无匹配进程与热身期 (cpu == nil) 边界。
        var disabledRule = appRule
        disabledRule.enabled = false
        #expect(
            engine.evaluate(
                rules: [disabledRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(320)
            ).isEmpty)
        #expect(engine.runtime(for: disabledRule.id).consecutiveHits == 0)

        #expect(
            engine.evaluate(rules: [appRule], samples: [], now: baseTime.addingTimeInterval(330)).isEmpty)
        #expect(engine.runtime(for: appRule.id).lastObservedCPU == nil)

        let warmupSample = WatchdogProcessSample(
            id: ProcessID(pid: 201, start: 1), name: "Google Chrome Helper", cpu: nil,
            executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        #expect(
            engine.evaluate(rules: [appRule], samples: [warmupSample], now: baseTime.addingTimeInterval(340))
                .isEmpty)

        // 单进程 + 仅结束动作：只精准终止超标子进程，不连坐低负载主进程。
        let singleKillRule = CPUWatchdogRule(
            name: "Chrome Helper Kill",
            targetKind: .application,
            appBundlePath: "/Applications/Google Chrome.app",
            cpuThreshold: 100,
            consecutiveChecks: 1,
            checkIntervalSeconds: 2,
            aggregation: .singleProcess,
            action: .terminateGracefulThenForce
        )
        let singleTriggers = engine.evaluate(
            rules: [singleKillRule], samples: [mainProc, helperHigh], now: baseTime.addingTimeInterval(350))
        #expect(singleTriggers.count == 1)
        #expect(singleTriggers[0].targets.map(\.id.pid) == [201])

        // 3. 热身帧 (cpu == nil) 不应消耗 lastEvaluatedAt，紧随其后的首帧有效 CPU 必须立即计入超标。
        var freshEngine = CPUWatchdogEngine(currentPID: 999)
        let slowRule = CPUWatchdogRule(
            name: "SlowInterval",
            targetKind: .application,
            appBundlePath: "/Applications/Google Chrome.app/",
            cpuThreshold: 100,
            consecutiveChecks: 1,
            checkIntervalSeconds: 60,
            action: .notifyOnly
        ).sanitized()
        #expect(slowRule.appBundlePath == "/Applications/Google Chrome.app")
        #expect(slowRule.canAutoRestart)
        let tildeRule = CPUWatchdogRule(
            name: "UserBin", targetKind: .executable, executablePath: "~/bin/worker/"
        ).sanitized()
        #expect(tildeRule.executablePath == NSHomeDirectory() + "/bin/worker")
        #expect(freshEngine.evaluate(rules: [slowRule], samples: [warmupSample], now: baseTime).isEmpty)
        let afterWarmup = freshEngine.evaluate(
            rules: [slowRule], samples: [helperHigh], now: baseTime.addingTimeInterval(1))
        #expect(afterWarmup.count == 1)

        // 4. 系统时钟回拨（NTP 校时）后规则不能陷入长时间冻结，仍能按正常节拍恢复评估。
        var clockEngine = CPUWatchdogEngine(currentPID: 999)
        let clockRule = CPUWatchdogRule(
            name: "ClockRule",
            targetKind: .application,
            appBundlePath: "/Applications/Google Chrome.app",
            cpuThreshold: 100,
            consecutiveChecks: 2,
            checkIntervalSeconds: 60,
            action: .notifyOnly,
            cooldownSeconds: 60
        )
        #expect(
            clockEngine.evaluate(rules: [clockRule], samples: [helperHigh], now: baseTime.addingTimeInterval(1000))
                .isEmpty)
        #expect(clockEngine.runtime(for: clockRule.id).consecutiveHits == 1)
        // 时钟回拨 500 秒后继续正常采样两次，必须能触发而非冻结 500 秒。
        #expect(
            clockEngine.evaluate(rules: [clockRule], samples: [helperHigh], now: baseTime.addingTimeInterval(500))
                .isEmpty)
        let recovered = clockEngine.evaluate(
            rules: [clockRule], samples: [helperHigh], now: baseTime.addingTimeInterval(560))
        #expect(recovered.count == 1)
    }

    @MainActor @Test func watchdogExecutorHandlesAllActionsCustomCommandAndLiveSubprocess() async throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var calls: [(Int32, ProcessTerminationMode)] = []
            var aliveSet: Set<Int32> = []
            var nextResult: ProcessTerminationResult?
            var launchedApps: [(URL, Bool)] = []
            var commands: [String] = []
            var commandError: Error?
            var launchError: Error?

            func terminate(_ target: ProcessTerminationTarget, _ mode: ProcessTerminationMode)
                -> ProcessTerminationResult
            {
                lock.withLock {
                    calls.append((target.pid, mode))
                    if let nextResult { return nextResult }
                    if mode == .force { aliveSet.remove(target.pid) }
                    return .signalSent(mode)
                }
            }

            func isAlive(_ pid: Int32) -> Bool {
                lock.withLock { aliveSet.contains(pid) }
            }

            func recordLaunch(_ url: URL, _ bg: Bool) throws {
                try lock.withLock {
                    launchedApps.append((url, bg))
                    if let launchError { throw launchError }
                }
            }

            func recordCommand(_ cmd: String) throws {
                try lock.withLock {
                    commands.append(cmd)
                    if let commandError { throw commandError }
                }
            }

            func reset(alive: Set<Int32> = [], result: ProcessTerminationResult? = nil) {
                lock.withLock {
                    calls.removeAll()
                    aliveSet = alive
                    nextResult = result
                    launchedApps.removeAll()
                    commands.removeAll()
                    commandError = nil
                    launchError = nil
                }
            }
        }

        let rec = Recorder()
        let executor = WatchdogActionExecutor(
            terminateProcess: { target, mode in rec.terminate(target, mode) },
            isProcessAlive: { pid, _ in rec.isAlive(pid) },
            sleep: { _ in },
            launchApp: { url, bg in try rec.recordLaunch(url, bg) },
            runCommand: { cmd in try rec.recordCommand(cmd) },
            fileExists: { path in path == "/Applications/Demo.app" }
        )

        let sample = WatchdogProcessSample(
            id: ProcessID(pid: 400, start: 99), name: "Demo", cpu: 150,
            executablePath: "/Applications/Demo.app/Contents/MacOS/Demo")

        // 1. 熔断事件与仅提醒。
        let breakerEvent = await executor.execute(
            WatchdogTrigger(
                rule: CPUWatchdogRule(name: "Demo", action: .killAndRestart),
                measuredCPU: 150, targets: [sample], kind: .tripCircuitBreaker(recentRestarts: 3)))
        #expect(breakerEvent.outcome == .circuitBroken)

        let notifyEvent = await executor.execute(
            WatchdogTrigger(
                rule: CPUWatchdogRule(name: "Demo", action: .notifyOnly),
                measuredCPU: 120, targets: [sample], kind: .execute))
        #expect(notifyEvent.outcome == .notified)

        // 2. 优雅退出超时后自动补发 SIGKILL 强杀并成功重启 .app。
        rec.reset(alive: [400])
        let appRestartRule = CPUWatchdogRule(
            name: "Demo", targetKind: .application, appBundlePath: "/Applications/Demo.app",
            action: .killAndRestart, gracefulTimeoutSeconds: 1, relaunchInBackground: true)
        let restarted = await executor.execute(
            WatchdogTrigger(rule: appRestartRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(restarted.outcome == .succeeded)
        #expect(rec.calls.map(\.1) == [.graceful, .force])
        #expect(rec.launchedApps.count == 1 && rec.launchedApps[0].1 == true)

        // 3. 权限不足时绝不执行重启。
        rec.reset(alive: [400], result: .permissionDenied)
        let denied = await executor.execute(
            WatchdogTrigger(rule: appRestartRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(denied.outcome == .failed)
        #expect(rec.launchedApps.isEmpty && rec.commands.isEmpty)

        // 4. .app 路径缺失与启动失败分支。
        rec.reset(alive: [])
        let missingAppRule = CPUWatchdogRule(
            name: "Gone", targetKind: .application, appBundlePath: "/Applications/Missing.app",
            action: .killAndRestart)
        let missingEvent = await executor.execute(
            WatchdogTrigger(rule: missingAppRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(missingEvent.outcome == .failed && missingEvent.detail.contains("未找到"))

        rec.reset(alive: [])
        rec.launchError = NSError(domain: "Launch", code: 1, userInfo: [NSLocalizedDescriptionKey: "打开失败"])
        let launchFailed = await executor.execute(
            WatchdogTrigger(rule: appRestartRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(launchFailed.outcome == .failed && launchFailed.detail.contains("打开失败"))

        // 5. 命令行进程未填自定义命令时结束但提示无法自动重启；填写自定义命令后优先执行。
        rec.reset(alive: [])
        let cliNoCmd = CPUWatchdogRule(
            name: "node", targetKind: .executable, executablePath: "/usr/local/bin/node",
            action: .killAndRestart)
        let noCmdEvent = await executor.execute(
            WatchdogTrigger(rule: cliNoCmd, measuredCPU: 180, targets: [sample], kind: .execute))
        #expect(noCmdEvent.outcome == .failed && noCmdEvent.detail.contains("自定义重启命令"))

        rec.reset(alive: [])
        var cliWithCmd = cliNoCmd
        cliWithCmd.customRestartCommand = "echo restarted"
        let cmdOK = await executor.execute(
            WatchdogTrigger(rule: cliWithCmd, measuredCPU: 180, targets: [sample], kind: .execute))
        #expect(cmdOK.outcome == .succeeded && rec.commands == ["echo restarted"])

        rec.reset(alive: [])
        rec.commandError = NSError(domain: "Cmd", code: 2, userInfo: [NSLocalizedDescriptionKey: "命令报错"])
        let cmdFail = await executor.execute(
            WatchdogTrigger(rule: cliWithCmd, measuredCPU: 180, targets: [sample], kind: .execute))
        #expect(cmdFail.outcome == .failed && cmdFail.detail.contains("命令报错"))

        // 6. 直接强制结束、空目标与顽固存活失败分支。
        rec.reset(alive: [])
        let forceRule = CPUWatchdogRule(name: "Demo", action: .forceKill)
        let forceEvent = await executor.execute(
            WatchdogTrigger(rule: forceRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(forceEvent.outcome == .succeeded && rec.calls.map(\.1) == [.force])

        let emptyTargets = await executor.execute(
            WatchdogTrigger(rule: forceRule, measuredCPU: 150, targets: [], kind: .execute))
        #expect(emptyTargets.outcome == .failed)

        rec.reset(alive: [400], result: .protectedProcess("核心进程"))
        let protectedEvent = await executor.execute(
            WatchdogTrigger(rule: forceRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(protectedEvent.outcome == .failed && protectedEvent.detail == "核心进程")

        let stubbornExecutor = WatchdogActionExecutor(
            terminateProcess: { _, mode in .signalSent(mode) },
            isProcessAlive: { _, _ in true },
            sleep: { _ in },
            launchApp: { _, _ in },
            runCommand: { _ in },
            fileExists: { _ in true }
        )
        let stubbornEvent = await stubbornExecutor.execute(
            WatchdogTrigger(rule: forceRule, measuredCPU: 150, targets: [sample], kind: .execute))
        #expect(stubbornEvent.outcome == .failed && stubbornEvent.detail.contains("未在超时内退出"))

        // 7. 真实子进程端到端实测：真实杀掉 /bin/sleep 子进程并通过自定义重启命令写入标记文件 + 捕获失败退出码。
        let fm = FileManager.default
        let marker = fm.temporaryDirectory.appendingPathComponent("mactask-restart-\(UUID().uuidString).txt")
        defer { try? fm.removeItem(at: marker) }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        let childPID = child.processIdentifier
        let startMicros = try #require(ProcessInspector.readStartMicros(pid: childPID))
        let liveSample = WatchdogProcessSample(
            id: ProcessID(pid: childPID, start: startMicros), name: "sleep", cpu: 150,
            executablePath: "/bin/sleep")
        let liveRule = CPUWatchdogRule(
            name: "sleep", targetKind: .executable, executablePath: "/bin/sleep",
            action: .killAndRestart, customRestartCommand: "printf 'restarted' > '\(marker.path)'")
        let liveEvent = await WatchdogActionExecutor.live.execute(
            WatchdogTrigger(rule: liveRule, measuredCPU: 150, targets: [liveSample], kind: .execute))
        child.waitUntilExit()
        #expect(liveEvent.outcome == .succeeded)
        #expect((try? String(contentsOf: marker, encoding: .utf8)) == "restarted")

        // 非零退出码的自定义命令应被显式捕获。
        await #expect(throws: Error.self) {
            try await WatchdogActionExecutor.runDetachedShellCommand("exit 42")
        }
    }

    @MainActor @Test func watchdogControllerPersistenceNotificationsAndBackgroundLifecycle() async throws {
        // 未打包态下 MacOSNotificationService 安全降级且不崩溃，并验证全部授权状态映射。
        let unbundled = MacOSNotificationService(isBundledAppProvider: { false })
        #expect(await unbundled.permissionStatus() == .unavailableInUnbundledRun)
        #expect(await unbundled.requestAuthorization() == .unavailableInUnbundledRun)
        #expect(await unbundled.post(title: "T", body: "B", identifier: "1") == false)
        #expect(MacOSNotificationService.mapStatus(.authorized) == .authorized)
        #expect(MacOSNotificationService.mapStatus(.provisional) == .authorized)
        #expect(MacOSNotificationService.mapStatus(.denied) == .denied)
        #expect(MacOSNotificationService.mapStatus(.notDetermined) == .notDetermined)

        final class MockNotifier: WatchdogNotificationDelivering, @unchecked Sendable {
            private let lock = NSLock()
            var status: NotificationPermissionStatus = .notDetermined
            var posted: [(String, String)] = []
            var openedSettings = 0

            func permissionStatus() async -> NotificationPermissionStatus { lock.withLock { status } }
            func requestAuthorization() async -> NotificationPermissionStatus {
                lock.withLock {
                    status = .authorized
                    return status
                }
            }
            func post(title: String, body: String, identifier: String) async -> Bool {
                lock.withLock {
                    guard status == .authorized else { return false }
                    posted.append((title, body))
                    return true
                }
            }
            @MainActor func openSystemSettings() { lock.withLock { openedSettings += 1 } }
        }

        let fm = FileManager.default
        let tempFile = fm.temporaryDirectory.appendingPathComponent("mactask-watchdog-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: tempFile) }

        let notifier = MockNotifier()
        let executor = WatchdogActionExecutor(
            terminateProcess: { _, mode in .signalSent(mode) },
            isProcessAlive: { _, _ in false },
            sleep: { _ in },
            launchApp: { _, _ in },
            runCommand: { _ in },
            fileExists: { _ in true }
        )
        let controller = CPUWatchdogController(
            storageURL: tempFile, executor: executor, notifier: notifier, currentPID: 999)
        defer { controller.setSleeping(true) }

        await controller.refreshNotificationStatus()
        #expect(controller.notificationPermission == .notDetermined)
        await controller.requestNotificationPermission()
        #expect(controller.notificationPermission == .authorized)
        controller.openNotificationSettings()
        #expect(notifier.openedSettings == 1)
        await controller.sendTestNotification()
        #expect(notifier.posted.count == 1)

        var notices: [String] = []
        controller.onNotice = { notices.append($0) }

        // 先假设 UI 轮询活跃，添加规则后不应开启重复的后台巡检。
        controller.setMonitorPollingActive(true)
        let rule = CPUWatchdogRule(
            name: "RunawayApp",
            targetKind: .application,
            appBundlePath: "/Applications/Runaway.app",
            cpuThreshold: 80,
            consecutiveChecks: 2,
            checkIntervalSeconds: 2,
            action: .killAndRestart,
            cooldownSeconds: 60,
            sendSystemNotification: true
        )
        controller.addOrUpdateRule(rule)
        #expect(controller.rules.count == 1)
        #expect(!controller.isBackgroundPolling)

        let row = ProcessRow(
            id: ProcessID(pid: 600, start: 1), name: "RunawayApp", cpu: 140, memory: 1024,
            executablePath: "/Applications/Runaway.app/Contents/MacOS/RunawayApp")
        #expect(controller.hasRuleMatching(process: row))

        let t0 = Date(timeIntervalSince1970: 50_000)
        controller.ingest(snapshot: Snapshot(timestamp: t0, rows: [row]))
        controller.ingest(snapshot: Snapshot(timestamp: t0.addingTimeInterval(3), rows: [row]))
        try await waitUntil { controller.events.count == 1 && notifier.posted.count == 2 }
        #expect(controller.events[0].outcome == .succeeded)
        #expect(notices.last?.contains("RunawayApp") == true)

        // UI 关闭（Monitor 停止轮询）时自动切换至后台低功耗巡检；休眠或总开关关闭时停止。
        controller.setMonitorPollingActive(false)
        #expect(controller.isBackgroundPolling)
        controller.setSleeping(true)
        #expect(!controller.isBackgroundPolling)
        controller.setSleeping(false)
        #expect(controller.isBackgroundPolling)
        controller.isEnabled = false
        #expect(!controller.isBackgroundPolling)
        controller.isEnabled = true

        // 更新已有规则，并验证通过 attach(to: monitor) 联动快照与休眠状态。
        var updatedRule = rule
        updatedRule.action = .notifyOnly
        updatedRule.consecutiveChecks = 1
        updatedRule.cooldownSeconds = 10
        controller.addOrUpdateRule(updatedRule)
        #expect(controller.rules.count == 1 && controller.rules[0].action == .notifyOnly)

        let liveMonitor = Monitor(mainOcclusionGrace: .zero)
        defer { liveMonitor.setSleeping(true) }
        controller.attach(to: liveMonitor)
        liveMonitor.apply(Snapshot(timestamp: t0.addingTimeInterval(100), rows: [row]))
        try await waitUntil { controller.events.count == 2 }
        #expect(controller.events[0].outcome == .notified)
        liveMonitor.setSleeping(true)
        #expect(!controller.isBackgroundPolling)
        liveMonitor.setSleeping(false)

        // t0+3 已有 1 次重启在 10 分钟窗口内，将熔断上限改为 1 后在 t0+200 直接触发熔断，t0+220 被拦截不再新增事件。
        var breakerRule = updatedRule
        breakerRule.action = .killAndRestart
        breakerRule.maxRestartsPerWindow = 1
        breakerRule.cooldownSeconds = 10
        controller.addOrUpdateRule(breakerRule)
        controller.evaluateSamples([WatchdogProcessSample(row: row)], now: t0.addingTimeInterval(200))
        try await waitUntil { controller.events.count == 3 }
        #expect(controller.events[0].outcome == .circuitBroken)
        controller.evaluateSamples([WatchdogProcessSample(row: row)], now: t0.addingTimeInterval(220))
        #expect(controller.events.count == 3)

        // 持久化验证：重新加载可恢复规则与触发记录。
        let reloaded = CPUWatchdogController(storageURL: tempFile, executor: executor, notifier: notifier)
        defer { reloaded.setSleeping(true) }
        #expect(reloaded.rules.count == 1 && reloaded.rules[0].name == "RunawayApp")
        #expect(reloaded.events.count == 3)

        // 切换规则开关、重置熔断、清空日志与删除规则。
        controller.toggleRule(id: rule.id, enabled: false)
        #expect(controller.enabledRuleCount == 0 && !controller.isBackgroundPolling)
        controller.toggleRule(id: rule.id, enabled: true)
        controller.resetCircuitBreaker(id: rule.id)
        controller.clearEvents()
        #expect(controller.events.isEmpty)
        controller.deleteRule(id: rule.id)
        #expect(controller.rules.isEmpty)

        // 后台采样器真实两帧冒烟（验证 CPU 增量计算与元数据缓存命中）。
        let bgSampler = WatchdogBackgroundSampler()
        let firstBg = await bgSampler.sample(reset: true)
        #expect(firstBg.contains { $0.id.pid == getpid() })
        try await Task.sleep(for: .milliseconds(200))
        let secondBg = await bgSampler.sample(reset: false)
        let selfBg = try #require(secondBg.first { $0.id.pid == getpid() })
        #expect(selfBg.cpu != nil)
        #expect(selfBg.executablePath != nil)
    }

    @MainActor @Test func watchdogDoesNotRetriggerOrTripBreakerWhileActionIsInFlight() async throws {
        let fm = FileManager.default
        let tempFile = fm.temporaryDirectory.appendingPathComponent(
            "mactask-wd-inflight-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: tempFile) }

        // 模拟优雅退出耗时超过冷却时间（例如 gracefulTimeout=20s，cooldown=10s）。
        let gate = AsyncStream<Void>.makeStream()
        let executor = WatchdogActionExecutor(
            terminateProcess: { _, mode in .signalSent(mode) },
            isProcessAlive: { _, _ in true },
            sleep: { _ in
                for await _ in gate.stream { break }
            },
            launchApp: { _, _ in },
            runCommand: { _ in },
            fileExists: { _ in true }
        )
        let controller = CPUWatchdogController(storageURL: tempFile, executor: executor, currentPID: 999)
        defer { controller.setSleeping(true) }
        controller.setMonitorPollingActive(true)

        let rule = CPUWatchdogRule(
            name: "SlowExit",
            targetKind: .application,
            appBundlePath: "/Applications/SlowExit.app",
            cpuThreshold: 80,
            consecutiveChecks: 1,
            checkIntervalSeconds: 2,
            action: .killAndRestart,
            gracefulTimeoutSeconds: 20,
            cooldownSeconds: 10,
            maxRestartsPerWindow: 1,
            sendSystemNotification: false
        )
        controller.addOrUpdateRule(rule)

        let sample = WatchdogProcessSample(
            id: ProcessID(pid: 888, start: 1), name: "SlowExit", cpu: 150,
            executablePath: "/Applications/SlowExit.app/Contents/MacOS/SlowExit")
        let t0 = Date(timeIntervalSince1970: 90_000)

        // t=0 触发第 1 次执行，此时执行器正阻塞在优雅退出等待中。
        controller.evaluateSamples([sample], now: t0)
        // t=15 已超过 cooldownSeconds(10)，但第 1 次执行仍在途：绝不能重复记账重启次数或静默熔断！
        controller.evaluateSamples([sample], now: t0.addingTimeInterval(15))
        #expect(controller.runtimeByRule[rule.id]?.circuitBroken == false)
        #expect(controller.runtimeByRule[rule.id]?.restartTimestamps.count == 1)

        // 释放阻塞使任务收尾。
        gate.continuation.finish()
        try await waitUntil { !controller.events.isEmpty }
        #expect(controller.events.count == 1)
    }

    // MARK: - 渐进式续航估算器与零新增定时器搭车采样

    @Test func batteryRuntimeEstimatorProgressiveStagesSpikeRejectionAndSleepIsolation() throws {
        func makeBattery(
            level: Int = 50,
            external: Bool = false,
            charging: Bool = false,
            batWatts: Double? = -6.0,
            sysLoadWatts: Double? = 6.0,
            sysMinutes: Int? = 200,
            rawMAh: Int? = 2_000,
            voltageMV: Int? = 12_000
        ) -> BatteryTelemetry {
            BatteryTelemetry(
                levelPercent: level,
                isCharging: charging,
                externalConnected: external,
                adapterWatts: external ? 67 : nil,
                adapterName: nil,
                systemPowerInWatts: external ? 20 : nil,
                batteryPowerWatts: batWatts,
                systemLoadWatts: sysLoadWatts,
                timeRemainingMinutes: sysMinutes,
                cycleCount: 100,
                healthPercent: 95,
                rawCurrentCapacityMAh: rawMAh,
                voltageMV: voltageMV
            )
        }

        // 1. BatteryTelemetry 物理能量解析与展示取整规则。
        let parsedRaw = try #require(
            AppleSmartBatteryParser.parse([
                "CurrentCapacity": 55,
                "MaxCapacity": 100,
                "IsCharging": false,
                "ExternalConnected": false,
                "AppleRawCurrentCapacity": 2500,
                "Voltage": 12000,
                "AvgTimeToEmpty": 180,
                "PowerTelemetryData": ["BatteryPower": -6000, "SystemLoad": 6000],
            ])
        )
        #expect(parsedRaw.rawCurrentCapacityMAh == 2500)
        #expect(parsedRaw.voltageMV == 12000)
        #expect(parsedRaw.remainingWattHours == 30.0)
        #expect(parsedRaw.displayRemainingMinutes == 180)
        let estSample = BatteryRuntimeEstimate(
            minutes: 245, stage: .blending, activeDischargeSeconds: 420, smoothedWatts: 7.3, systemMinutes: 180)
        let withEst = parsedRaw.withEstimatedRuntime(estSample)
        #expect(withEst.displayRemainingMinutes == 245)
        #expect(withEst.compactBadgeText == "电池 55% · 剩 4h 5m")
        #expect(estSample.tooltipDetail.contains("4h 5m"))
        #expect(estSample.tooltipDetail.contains("渐进融合中"))
        #expect(estSample.tooltipDetail.contains("系统芯片原值 3h"))
        #expect(BatteryRuntimeEstimate.Stage.systemWarmup.label == "初始参考系统值")
        #expect(BatteryRuntimeEstimate.Stage.steady.label == "稳态估算")

        #expect(BatteryRuntimeEstimator.roundForDisplay(0) == 1)
        #expect(BatteryRuntimeEstimator.roundForDisplay(42.6) == 43)
        #expect(BatteryRuntimeEstimator.roundForDisplay(60.2) == 60)
        #expect(BatteryRuntimeEstimator.roundForDisplay(142.4) == 140)
        #expect(BatteryRuntimeEstimator.roundForDisplay(143.0) == 145)

        // 2. 插电 / 充电 / nil 电池均重置状态，初始采样节拍为 60s。
        var estimator = BatteryRuntimeEstimator()
        let t0 = Date(timeIntervalSince1970: 50_000)
        #expect(estimator.recommendedSamplingInterval == 60)
        let nilRes = estimator.update(battery: nil, now: t0)
        #expect(nilRes == nil)
        let extRes = estimator.update(battery: makeBattery(external: true), now: t0)
        #expect(extRes == nil)
        let chgRes = estimator.update(battery: makeBattery(external: false, charging: true), now: t0)
        #expect(chgRes == nil)

        // 3. 第一阶段 (0~120s)：初始参考系统值，采样节拍切换为 15s；无系统值时回退模型。
        let firstRaw = estimator.update(
            battery: makeBattery(batWatts: -6.0, sysMinutes: 180, rawMAh: 2_000), now: t0)
        let first = try #require(firstRaw)
        #expect(first.stage == .systemWarmup)
        #expect(first.minutes == 180)
        #expect(estimator.recommendedSamplingInterval == 15)

        // 逆向时间戳容错不崩溃。
        _ = estimator.update(
            battery: makeBattery(batWatts: -6.0, sysMinutes: 180, rawMAh: 2_000), now: t0.addingTimeInterval(-5))
        #expect(estimator.activeDischargeSeconds == 0)

        // 突发 45W 瞬时尖峰（单点脉冲），3 点中位数滤波应将其抑制掉，不拉崩平滑功率。
        _ = estimator.update(
            battery: makeBattery(batWatts: -45.0, sysMinutes: 180, rawMAh: 1_995), now: t0.addingTimeInterval(30))
        let afterSpikeRaw = estimator.update(
            battery: makeBattery(batWatts: -6.0, sysMinutes: 180, rawMAh: 1_990),
            now: t0.addingTimeInterval(60))
        let afterSpike = try #require(afterSpikeRaw)
        #expect(afterSpike.stage == .systemWarmup)
        #expect((afterSpike.smoothedWatts ?? 99) < 8.0)

        // 4. 第二阶段 (120~900s)：渐进融合，采样节拍放缓至 30s；限速防抖约束单步剧烈跳变。
        var t = t0.addingTimeInterval(60)
        var currentMAh = 1_990
        var lastEstimate = afterSpike
        // 持续稳定 6W 放电，物理剩余能量约 24 Wh -> 理论 240 分钟，而系统芯片偏保守报 150 分钟。
        for _ in 0..<10 {
            t = t.addingTimeInterval(30)
            currentMAh -= 4
            let stepEst = estimator.update(
                battery: makeBattery(batWatts: -6.0, sysMinutes: 150, rawMAh: currentMAh, voltageMV: 12_000),
                now: t
            )
            lastEstimate = try #require(stepEst)
        }
        #expect(lastEstimate.stage == .blending)
        #expect(estimator.recommendedSamplingInterval == 30)
        #expect(lastEstimate.minutes > 150 && lastEstimate.minutes < 245)

        // 5. 第三阶段 (>=900s)：稳态叠加 60% 长期库仑计掉电速率 + 40% EMA，采样节拍放缓至 60s。
        // 模拟实际掉电速率约 9W（每分钟掉 12.5 mAh @ 12V -> 0.15 Wh/min = 9W），而瞬时传感器报 6W、系统报 100m。
        for _ in 0..<18 {
            t = t.addingTimeInterval(60)
            currentMAh = max(400, currentMAh - 13)
            let stepEst = estimator.update(
                battery: makeBattery(batWatts: -6.0, sysMinutes: 100, rawMAh: currentMAh, voltageMV: 12_000),
                now: t
            )
            lastEstimate = try #require(stepEst)
        }
        #expect(lastEstimate.stage == .steady)
        #expect(estimator.recommendedSamplingInterval == 60)
        // 稳态有效功率应介于 EMA (6W) 与长期库仑计 (~9.3W) 之间，且显著高于单纯 6W。
        let steadyWatts = try #require(lastEstimate.smoothedWatts)
        #expect(steadyWatts > 7.2 && steadyWatts < 9.8)

        // 6. 休眠断层隔离：时间跳跃 1800s (> 180s) 不计入 activeDischargeSeconds，不污染耗电速率。
        let activeBeforeSleep = estimator.activeDischargeSeconds
        let afterGapRaw = estimator.update(
            battery: makeBattery(batWatts: -6.0, sysMinutes: 140, rawMAh: currentMAh - 5, voltageMV: 12_000),
            now: t.addingTimeInterval(1_800)
        )
        let afterGap = try #require(afterGapRaw)
        #expect(afterGap.activeDischargeSeconds == activeBeforeSleep)
        estimator.handleSleepInterruption()
        #expect(estimator.activeDischargeSeconds == activeBeforeSleep)

        // 7. 系统值为 nil 时使用 systemLoadWatts 回退模型；两者皆无时返回 nil。
        var fallbackEstimator = BatteryRuntimeEstimator()
        let fallbackRaw = fallbackEstimator.update(
            battery: makeBattery(
                batWatts: nil, sysLoadWatts: 8.0, sysMinutes: nil, rawMAh: 2_000, voltageMV: 12_000),
            now: t0
        )
        let fallbackEst = try #require(fallbackRaw)
        #expect(fallbackEst.minutes == 180)
        #expect(fallbackEst.systemMinutes == nil)
        #expect(!fallbackEst.tooltipDetail.contains("系统芯片原值"))

        var emptyEstimator = BatteryRuntimeEstimator()
        let emptyRaw = emptyEstimator.update(
            battery: makeBattery(
                batWatts: nil, sysLoadWatts: nil, sysMinutes: nil, rawMAh: nil, voltageMV: nil),
            now: t0
        )
        #expect(emptyRaw == nil)
    }

    @Test func systemSamplerPiggybacksBatteryRuntimeAndThrottlesReads() async throws {
        final class CountingBatteryEnergyReader: SystemEnergyReadingProvider, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var fullReadCount = 0
            private(set) var batteryOnlyReadCount = 0

            private func sampleBattery() -> BatteryTelemetry {
                BatteryTelemetry(
                    levelPercent: 60,
                    isCharging: false,
                    externalConnected: false,
                    adapterWatts: nil,
                    adapterName: nil,
                    systemPowerInWatts: nil,
                    batteryPowerWatts: -6.0,
                    systemLoadWatts: 6.0,
                    timeRemainingMinutes: 190,
                    cycleCount: 80,
                    healthPercent: 96,
                    rawCurrentCapacityMAh: 2_000,
                    voltageMV: 12_000
                )
            }

            func read() -> SystemEnergyReading {
                lock.withLock { fullReadCount += 1 }
                return SystemEnergyReading.compose(
                    smcSystemWatts: 6.2, smcAdapterWatts: nil, battery: sampleBattery(),
                    thermalState: .nominal, isLowPowerModeEnabled: false)
            }

            func readBatteryOnly() -> BatteryTelemetry? {
                lock.withLock { batteryOnlyReadCount += 1 }
                return sampleBattery()
            }
        }

        let reader = CountingBatteryEnergyReader()
        let sampler = SystemSampler(energyReader: reader)
        let t0 = Date(timeIntervalSince1970: 80_000)

        // 首帧 status 搭车读取 1 次单节点电池（不触发完整 SMC 读取）。
        _ = await sampler.status(reset: true, now: t0)
        #expect(reader.batteryOnlyReadCount == 1)
        #expect(reader.fullReadCount == 0)

        // 5 秒内再次 status：按 15s 预热节拍节流，不重复访问 IOKit 电池节点。
        _ = await sampler.status(reset: false, now: t0.addingTimeInterval(5))
        #expect(reader.batteryOnlyReadCount == 1)

        // 满 16 秒后再次 status：放行第 2 次搭车采样。
        _ = await sampler.status(reset: false, now: t0.addingTimeInterval(16))
        #expect(reader.batteryOnlyReadCount == 2)

        // 打开面板触发完整 sample 时，返回快照已自动挂载同源的渐进续航估算。
        let snap = await sampler.sample(reset: true, now: t0.addingTimeInterval(30))
        #expect(reader.fullReadCount == 1)
        let est = try #require(snap.energy?.battery?.estimatedRuntime)
        #expect(est.minutes == 190)
        #expect(est.stage == .systemWarmup)

        // 整机休眠重置后，下一次 status 会重新建立 1h 窗口与电池采样锚点。
        await sampler.handleSystemSleep()
        _ = await sampler.status(reset: true, now: t0.addingTimeInterval(3_600))
        #expect(reader.batteryOnlyReadCount == 3)
    }

    @MainActor @Test func watchdogIngestEarlyReturnsWhenDisabledSleepingOrWithoutRules() {
        let fm = FileManager.default
        let tempFile = fm.temporaryDirectory.appendingPathComponent("mactask-wd-early-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: tempFile) }

        let controller = CPUWatchdogController(storageURL: tempFile, currentPID: 999)
        let row = ProcessRow(
            id: ProcessID(pid: 42, start: 10),
            name: "Worker",
            cpu: 250,
            memory: 1024,
            executablePath: "/Applications/Worker.app/Contents/MacOS/Worker"
        )
        let snap = Snapshot(timestamp: Date(), cpu: 50, rows: [row])

        // 1. 无规则时直接早返回，不产生事件或运行态条目。
        controller.ingest(snapshot: snap)
        #expect(controller.runtimeByRule.isEmpty)
        #expect(controller.events.isEmpty)

        // 2. 添加规则但关闭总开关时早返回，不累计超标命中。
        let rule = CPUWatchdogRule(
            name: "Worker",
            targetKind: .application,
            appBundlePath: "/Applications/Worker.app",
            cpuThreshold: 100,
            consecutiveChecks: 1,
            checkIntervalSeconds: 2,
            action: .notifyOnly
        )
        controller.addOrUpdateRule(rule)
        controller.isEnabled = false
        controller.ingest(snapshot: snap)
        #expect(controller.runtimeByRule[rule.id]?.consecutiveHits == 0)
        #expect(controller.events.isEmpty)

        // 3. 休眠状态下早返回，不触发规则。
        controller.isEnabled = true
        controller.setSleeping(true)
        controller.ingest(snapshot: snap)
        #expect(controller.runtimeByRule[rule.id]?.consecutiveHits == 0)
        #expect(controller.events.isEmpty)
    }
}
