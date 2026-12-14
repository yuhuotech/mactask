import Darwin
import Foundation

actor SystemSampler {
    private var statusTicks: CPUTicks?
    private var traffic: NetworkTraffic?
    private var previousTicks: CPUTicks?
    private var previousTime: UInt64?
    private var previousUsage: [ProcessID: UInt64] = [:]
    private var processNames: [ProcessID: (comm: String, full: String)] = [:]
    private var disk: Capacity?
    private var lastDiskRead: Date?

    func status(reset: Bool) -> StatusReading {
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
        return result
    }

    func sample(reset: Bool) -> Snapshot {
        if reset {
            previousTicks = nil
            previousTime = nil
            previousUsage.removeAll(keepingCapacity: true)
            processNames.removeAll(keepingCapacity: true)
        }

        var result = Snapshot()
        let now = Date()
        result.timestamp = now
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ticks = cpuTicks(host)
        if let ticks, let previousTicks { result.cpu = ticks.percent(since: previousTicks) }
        if ticks == nil { result.warnings.append("CPU 读取失败") }
        previousTicks = ticks
        result.memory = memoryUsage(host)
        if result.memory == nil { result.warnings.append("内存读取失败") }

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
                result.warnings.append("启动盘读取失败（\(error.localizedDescription)）")
            }
        }
        result.disk = disk
        if disk == nil && lastDiskRead != nil { result.warnings.append("启动盘容量不可用") }

        do {
            try readProcesses(into: &result)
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

    private func processes() throws -> [kinfo_proc] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        // 两次 sysctl 之间可能有新进程启动。
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)
        let status = list.withUnsafeMutableBytes { bytes in
            size = bytes.count
            return sysctl(&mib, 4, bytes.baseAddress, &size, nil, 0)
        }
        guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        list.removeLast(list.count - size / stride)
        return list
    }

    private func readProcesses(into result: inout Snapshot) throws {
        let list = try processes()
        // ri_user_time、ri_system_time 和 mach_absolute_time 使用相同的时基。
        let time = mach_absolute_time()
        let elapsed = previousTime.map { time - $0 } ?? 0
        var usage = [ProcessID: UInt64](minimumCapacity: list.count)
        var nextNames = [ProcessID: (comm: String, full: String)](minimumCapacity: list.count)
        var denied = 0
        var failed = 0
        var buffer = [CChar](repeating: 0, count: 256)
        result.rows.reserveCapacity(list.count)
        for entry in list {
            var proc = entry.kp_proc
            guard proc.p_stat != SZOMB else { continue }
            let pid = proc.p_pid
            let start = proc.p_un.__p_starttime
            let id = ProcessID(pid: pid, start: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
            var info = rusage_info_v0()
            let status = withUnsafeMutableBytes(of: &info) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            }
            let usageError = errno
            var cpu: Double?
            var memory: UInt64?
            let comm = withUnsafeBytes(of: &proc.p_comm) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            var name = comm
            if status == 0 {
                guard info.ri_proc_exit_abstime == 0 else { continue }
                let total = info.ri_user_time + info.ri_system_time
                usage[id] = total
                cpu = ProcessRow.percent(current: total, previous: previousUsage[id], elapsed: elapsed)
                memory = info.ri_phys_footprint
                if let cached = processNames[id], cached.comm == comm {
                    name = cached.full
                } else {
                    let length = proc_name(pid, &buffer, 256)
                    if length > 0 {
                        name = String(
                            decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    }
                }
                nextNames[id] = (comm, name)
            } else {
                switch usageError {
                case ESRCH: continue
                case EPERM, EACCES: denied += 1
                default: failed += 1
                }
            }
            result.rows.append(ProcessRow(id: id, name: name, cpu: cpu, memory: memory))
        }
        previousUsage = usage
        processNames = nextNames
        previousTime = time
        result.rows.sort(by: ProcessOrder().precedes)
        if denied > 0 { result.warnings.append("\(denied) 个进程权限受限") }
        if failed > 0 { result.warnings.append("\(failed) 个进程读取失败") }
    }
}
