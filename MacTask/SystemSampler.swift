import Darwin
import Foundation

enum DarwinSysctl {
    typealias RawReader = (
        _ mib: inout [Int32],
        _ buffer: UnsafeMutableRawPointer?,
        _ size: inout Int
    ) -> Int32

    private static func systemReader(
        mib: inout [Int32],
        buffer: UnsafeMutableRawPointer?,
        size: inout Int
    ) -> Int32 {
        sysctl(&mib, UInt32(mib.count), buffer, &size, nil, 0) == 0 ? 0 : errno
    }

    static func readVariableBuffer(
        mib: [Int32],
        extraBytes: Int = 1024,
        maxAttempts: Int = 5,
        reader: RawReader = systemReader
    ) throws -> [UInt8] {
        var mutableMib = mib
        let attempts = max(1, maxAttempts)
        var lastError: Int32 = ENOMEM
        for attempt in 0..<attempts {
            var size = 0
            let probeError = reader(&mutableMib, nil, &size)
            guard probeError == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(probeError))
            }
            guard size > 0 else { return [] }
            let slack = max(0, extraBytes) << min(attempt, 4)
            var buffer = [UInt8](repeating: 0, count: size + slack)
            var actualSize = buffer.count
            let fillError = buffer.withUnsafeMutableBytes { raw in
                reader(&mutableMib, raw.baseAddress, &actualSize)
            }
            if fillError == 0 {
                let finalCount = min(actualSize, buffer.count)
                if finalCount < buffer.count {
                    buffer.removeLast(buffer.count - finalCount)
                }
                return buffer
            }
            lastError = fillError
            guard fillError == ENOMEM else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(fillError))
            }
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(lastError))
    }

    static func readProcessList(
        maxAttempts: Int = 5,
        reader: RawReader = systemReader
    ) throws -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        let attempts = max(1, maxAttempts)
        var lastError: Int32 = ENOMEM
        for attempt in 0..<attempts {
            var size = 0
            let probeError = reader(&mib, nil, &size)
            guard probeError == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(probeError))
            }
            guard size > 0 else { return [] }
            // 两次 sysctl 之间可能有新进程 fork，遇 ENOMEM 时逐轮扩大余量重试。
            let extraSlots = 64 << min(attempt, 4)
            var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + extraSlots)
            var actualSize = 0
            let fillError = list.withUnsafeMutableBytes { bytes in
                actualSize = bytes.count
                return reader(&mib, bytes.baseAddress, &actualSize)
            }
            if fillError == 0 {
                let count = min(actualSize / stride, list.count)
                if count < list.count {
                    list.removeLast(list.count - count)
                }
                return list
            }
            lastError = fillError
            guard fillError == ENOMEM else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(fillError))
            }
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(lastError))
    }
}

actor SystemSampler {
    private struct ProcessUsageSample {
        let cpuTicks: UInt64
        let energyNanojoules: UInt64
        let idleWakeups: UInt64
    }

    private struct ProcessMetaCache {
        let comm: String
        let full: String
        let executablePath: String?
    }

    private let energyReader: any SystemEnergyReadingProvider
    private let timebaseSecondsPerTick: Double
    private var statusTicks: CPUTicks?
    private var traffic: NetworkTraffic?
    private var previousTicks: CPUTicks?
    private var previousTime: UInt64?
    private var previousUsage: [ProcessID: ProcessUsageSample] = [:]
    private var processMeta: [ProcessID: ProcessMetaCache] = [:]
    private var energyWindow = EnergyWindowTracker()
    private var energyCycle = EnergyCycleTracker()
    private var lastBackgroundEnergyTick: Date?
    private var runtimeEstimator = BatteryRuntimeEstimator()
    private var lastBatteryPoll: Date?
    private var disk: Capacity?
    private var lastDiskRead: Date?

    init(energyReader: any SystemEnergyReadingProvider = LiveSystemEnergyReader()) {
        self.energyReader = energyReader
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        if info.denom > 0 {
            self.timebaseSecondsPerTick = Double(info.numer) / Double(info.denom) / 1_000_000_000.0
        } else {
            self.timebaseSecondsPerTick = 1.0 / 1_000_000_000.0
        }
    }

    func handleSystemSleep() {
        statusTicks = nil
        traffic = nil
        processMeta.removeAll(keepingCapacity: false)
        energyWindow.reset()
        energyCycle.handleSleepInterruption()
        lastBackgroundEnergyTick = nil
        lastBatteryPoll = nil
        runtimeEstimator.handleSleepInterruption()
    }

    func status(reset: Bool, now: Date = Date()) -> StatusReading {
        var result = StatusReading()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ticks = cpuTicks(host)
        if !reset, let ticks, let statusTicks { result.cpu = ticks.percent(since: statusTicks) }
        statusTicks = ticks
        do {
            let current = try NetworkTraffic.read()
            if !reset, let traffic { result.speed = current.speed(since: traffic) }
            traffic = current
        } catch {
            traffic = nil
            result.networkError = error.localizedDescription
        }
        // 零新增定时器：按续航估算器自适应间隔（15s→30s→60s）搭车读取单节点电池遥测；
        // 当 60s（低电量 120s）能耗检查点到期时复用同一次单节点电池读数，不额外访问 SMC 驱动。
        let checkpointInterval: TimeInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 120 : 60
        let shouldRecordEnergy =
            lastBackgroundEnergyTick.map({ now.timeIntervalSince($0) >= checkpointInterval }) ?? true
        let batteryInterval = runtimeEstimator.recommendedSamplingInterval
        let shouldPollBattery =
            shouldRecordEnergy || (lastBatteryPoll.map({ now.timeIntervalSince($0) >= batteryInterval }) ?? true)
        var polledBattery: BatteryTelemetry?
        if shouldPollBattery {
            let battery = energyReader.readBatteryOnly()
            _ = runtimeEstimator.update(battery: battery, now: now)
            lastBatteryPoll = now
            polledBattery = battery
        }
        if shouldRecordEnergy {
            let info = ProcessInfo.processInfo
            let lightweightEnergy = SystemEnergyReading.compose(
                smcSystemWatts: nil,
                smcAdapterWatts: nil,
                battery: polledBattery,
                thermalState: EnergyThermalState(info.thermalState),
                isLowPowerModeEnabled: info.isLowPowerModeEnabled
            )
            recordLightweightEnergyCheckpoint(now: now, energy: lightweightEnergy)
            lastBackgroundEnergyTick = now
        }
        return result
    }

    static func canQueryProcessRusage(entry: kinfo_proc, effectiveUID: uid_t) -> Bool {
        if effectiveUID == 0 { return true }
        return entry.kp_eproc.e_ucred.cr_uid == effectiveUID
            || entry.kp_eproc.e_pcred.p_ruid == effectiveUID
            || entry.kp_eproc.e_pcred.p_svuid == effectiveUID
    }

    private func recordLightweightEnergyCheckpoint(now: Date, energy: SystemEnergyReading?) {
        guard let list = try? DarwinSysctl.readProcessList() else { return }
        let euid = geteuid()
        var samples: [(id: ProcessID, totalEnergyNJ: UInt64)] = []
        samples.reserveCapacity(list.count)
        for entry in list {
            let proc = entry.kp_proc
            guard proc.p_stat != SZOMB, Self.canQueryProcessRusage(entry: entry, effectiveUID: euid) else {
                continue
            }
            let pid = proc.p_pid
            let start = proc.p_un.__p_starttime
            let id = ProcessID(pid: pid, start: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
            var info = rusage_info_v6()
            let st = withUnsafeMutableBytes(of: &info) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            }
            guard st == 0, info.ri_proc_exit_abstime == 0 else { continue }
            samples.append((id: id, totalEnergyNJ: info.ri_energy_nj &+ info.ri_billed_energy))
        }
        _ = energyWindow.record(samples: samples, now: now)
        _ = energyCycle.record(samples: samples, energy: energy, now: now)
    }

    func sample(reset: Bool, now: Date = Date()) -> Snapshot {
        if reset {
            previousTicks = nil
            previousTime = nil
            previousUsage.removeAll(keepingCapacity: true)
        }

        var result = Snapshot()
        result.timestamp = now
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ticks = cpuTicks(host)
        if let ticks, let previousTicks { result.cpu = ticks.percent(since: previousTicks) }
        if ticks == nil { result.warnings.append("CPU 读取失败") }
        previousTicks = ticks
        result.memory = memoryUsage(host)
        if result.memory == nil { result.warnings.append("内存读取失败") }
        let rawEnergy = energyReader.read()
        if let battery = rawEnergy.battery {
            let estimate = runtimeEstimator.update(battery: battery, now: now)
            lastBatteryPoll = now
            result.energy = rawEnergy.withBattery(battery.withEstimatedRuntime(estimate))
        } else {
            runtimeEstimator.reset()
            lastBatteryPoll = now
            result.energy = rawEnergy
        }

        if reset || lastDiskRead.map({ now.timeIntervalSince($0) >= 30 }) != false {
            do {
                let volume = try URL(fileURLWithPath: "/").resourceValues(
                    forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
                if let total = volume.volumeTotalCapacity, let free = volume.volumeAvailableCapacity,
                    total > 0, (0...total).contains(free)
                {
                    disk = Capacity(used: UInt64(total - free), total: UInt64(total))
                } else {
                    disk = nil
                }
                lastDiskRead = now
            } catch {
                disk = nil
                lastDiskRead = nil
                result.warnings.append("存储读取失败（\(error.localizedDescription)）")
            }
        }
        result.disk = disk
        if disk == nil && lastDiskRead != nil { result.warnings.append("存储容量不可用") }

        do {
            try readProcesses(into: &result, energy: result.energy, now: now)
        } catch {
            previousTime = nil
            previousUsage.removeAll()
            result.processError = "无法读取进程列表（\(error.localizedDescription)）"
        }
        return result
    }

    private func cpuTicks(_ host: host_t) -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutableBytes(of: &info) {
            host_statistics(host, HOST_CPU_LOAD_INFO, $0.bindMemory(to: integer_t.self).baseAddress, &count)
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    private func memoryUsage(_ host: host_t) -> Capacity? {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutableBytes(of: &vm) {
            host_statistics64(host, HOST_VM_INFO64, $0.bindMemory(to: integer_t.self).baseAddress, &count)
        }
        var pageSize: vm_size_t = 0
        guard status == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS,
            vm.internal_page_count >= vm.purgeable_count
        else { return nil }
        let app = UInt64(vm.internal_page_count - vm.purgeable_count)
        let used = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * UInt64(pageSize)
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0, used <= total else { return nil }
        return Capacity(used: used, total: total)
    }

    private func readProcesses(into result: inout Snapshot, energy: SystemEnergyReading?, now: Date) throws {
        let list = try DarwinSysctl.readProcessList()
        // ri_user_time、ri_system_time 和 mach_absolute_time 使用相同的时基。
        let time = mach_absolute_time()
        let elapsed = previousTime.map { time - $0 } ?? 0
        let elapsedSeconds = Double(elapsed) * timebaseSecondsPerTick
        var usage = [ProcessID: ProcessUsageSample](minimumCapacity: list.count)
        var nextMeta = [ProcessID: ProcessMetaCache](minimumCapacity: list.count)
        var energySamples: [(id: ProcessID, totalEnergyNJ: UInt64)] = []
        energySamples.reserveCapacity(list.count)
        var pendingRows:
            [(
                id: ProcessID, name: String, cpu: Double?, memory: UInt64?, energyWatts: Double?,
                idleWakeupsPerSecond: Double?, executablePath: String?
            )] = []
        pendingRows.reserveCapacity(list.count)
        var denied = 0
        var failed = 0
        let euid = geteuid()
        var buffer = [CChar](repeating: 0, count: 256)
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for entry in list {
            var proc = entry.kp_proc
            guard proc.p_stat != SZOMB else { continue }
            let pid = proc.p_pid
            let start = proc.p_un.__p_starttime
            let id = ProcessID(pid: pid, start: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
            let comm = withUnsafeBytes(of: &proc.p_comm) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            // 非 root 进程查询其他 UID 的 proc_pid_rusage 必然返回 EPERM，直接按 UID 预筛省去近三成无效系统调用。
            guard Self.canQueryProcessRusage(entry: entry, effectiveUID: euid) else {
                denied += 1
                pendingRows.append((id, comm, nil, nil, nil, nil, nil))
                continue
            }
            var info = rusage_info_v6()
            let status = withUnsafeMutableBytes(of: &info) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            }
            let usageError = errno
            var cpu: Double?
            var memory: UInt64?
            var energyWatts: Double?
            var idleWakeupsPerSecond: Double?
            var name = comm
            var executablePath: String?
            if status == 0 {
                guard info.ri_proc_exit_abstime == 0 else { continue }
                let totalCPU = info.ri_user_time &+ info.ri_system_time
                let totalEnergyNJ = info.ri_energy_nj &+ info.ri_billed_energy
                let idleWakeups = info.ri_pkg_idle_wkups
                let prev = previousUsage[id]
                usage[id] = ProcessUsageSample(
                    cpuTicks: totalCPU, energyNanojoules: totalEnergyNJ, idleWakeups: idleWakeups)
                energySamples.append((id: id, totalEnergyNJ: totalEnergyNJ))
                cpu = ProcessRow.percent(current: totalCPU, previous: prev?.cpuTicks, elapsed: elapsed)
                energyWatts = ProcessRow.energyWatts(
                    currentNanojoules: totalEnergyNJ, previousNanojoules: prev?.energyNanojoules,
                    elapsedSeconds: elapsedSeconds)
                idleWakeupsPerSecond = ProcessRow.rate(
                    current: idleWakeups, previous: prev?.idleWakeups, elapsedSeconds: elapsedSeconds)
                memory = info.ri_phys_footprint
                if let cached = processMeta[id], cached.comm == comm {
                    name = cached.full
                    executablePath = cached.executablePath
                } else {
                    let length = proc_name(pid, &buffer, 256)
                    if length > 0 {
                        name = String(
                            decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    }
                    let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
                    if pathLen > 0 {
                        executablePath = String(
                            decoding: pathBuffer.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    }
                }
                nextMeta[id] = ProcessMetaCache(comm: comm, full: name, executablePath: executablePath)
            } else {
                switch usageError {
                case ESRCH: continue
                case EPERM, EACCES: denied += 1
                default: failed += 1
                }
            }
            pendingRows.append(
                (id, name, cpu, memory, energyWatts, idleWakeupsPerSecond, executablePath)
            )
        }
        let windowJoules = energyWindow.record(samples: energySamples, now: now)
        let cycleResult = energyCycle.record(samples: energySamples, energy: energy, now: now)
        lastBackgroundEnergyTick = now
        result.energyWindowSeconds = energyWindow.observedWindowSeconds(at: now)
        result.energyCycleSummary = cycleResult.summary
        result.rows.reserveCapacity(pendingRows.count)
        for item in pendingRows {
            result.rows.append(
                ProcessRow(
                    id: item.id,
                    name: item.name,
                    cpu: item.cpu,
                    memory: item.memory,
                    energyWatts: item.energyWatts,
                    energy1hJoules: windowJoules[item.id],
                    energyCycleJoules: cycleResult.joules[item.id],
                    idleWakeupsPerSecond: item.idleWakeupsPerSecond,
                    executablePath: item.executablePath
                )
            )
        }
        previousUsage = usage
        processMeta = nextMeta
        previousTime = time
        result.rows.sort(by: ProcessOrder().precedes)
        if denied > 0 { result.warnings.append("\(denied) 个进程权限受限") }
        if failed > 0 { result.warnings.append("\(failed) 个进程读取失败") }
    }
}
