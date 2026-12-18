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
            energyWatts: 2.5, energy1hJoules: 900, idleWakeupsPerSecond: 10)
        let r2 = ProcessRow(
            id: ProcessID(pid: 20, start: 1), name: "Beta", cpu: 50, memory: 200,
            energyWatts: 0.4, energy1hJoules: 2_400, idleWakeupsPerSecond: 80)
        let r3 = ProcessRow(
            id: ProcessID(pid: 30, start: 1), name: "Gamma", cpu: nil, memory: nil,
            energyWatts: nil, energy1hJoules: nil, idleWakeupsPerSecond: nil)
        let snap = Snapshot(rows: [r2, r1, r3])
        // 默认按 1h能耗降序排序，同时保留实时功耗排序。
        #expect(EnergyOrder().column == .energy1h)
        #expect(snap.topEnergy.map(\.id.pid) == [20, 10])
        let instantOnlySnap = Snapshot(rows: [
            ProcessRow(id: ProcessID(pid: 1, start: 1), name: "Low", cpu: 1, memory: 1, energyWatts: 0.2),
            ProcessRow(id: ProcessID(pid: 2, start: 1), name: "High", cpu: 5, memory: 1, energyWatts: 2.2),
        ])
        #expect(instantOnlySnap.topEnergy.map(\.id.pid) == [2, 1])
        #expect(snap.filteredEnergy(query: "alp", order: EnergyOrder()).map(\.id.pid) == [10])
        #expect(snap.filteredEnergy(query: "", order: EnergyOrder()).map(\.id.pid) == [20, 10, 30])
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
        #expect(selfRow.idleWakeupsPerSecond != nil)
        #expect(selfRow.executablePath != nil)
        #expect(s2.energyWindowSeconds > 0)

        // 能耗色板（含 1h 累计能耗热度色）、守护色与动态量程曲线。
        #expect(LoadLevel.forProcessEnergy(nil) == .normal)
        #expect(LoadLevel.forProcessEnergy(0.2) == .normal)
        #expect(LoadLevel.forProcessEnergy(1.5) == .elevated)
        #expect(LoadLevel.forProcessEnergy(5.0) == .critical)
        #expect(LoadLevel.forProcessEnergy1h(nil) == .normal)
        #expect(LoadLevel.forProcessEnergy1h(100) == .normal)
        #expect(LoadLevel.forProcessEnergy1h(1_000) == .elevated)
        #expect(LoadLevel.forProcessEnergy1h(4_000) == .critical)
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
        #expect(monitor.selection == target.id)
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
}
