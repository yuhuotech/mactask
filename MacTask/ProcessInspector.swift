import AppKit
import Darwin
import Foundation

struct ProcessDetail: Equatable, Sendable {
    let pid: Int32
    let name: String
    let executablePath: String?
    let revealPath: String?
    let commandLine: String?
    let parentPID: Int32?
    let parentName: String?
    let userName: String?
    let architecture: String?
    let startedAt: Date?
    let startMicros: Int64?
    let threadCount: Int32?
    let cpuTimeSeconds: TimeInterval?
    let diskReadBytes: UInt64?
    let diskWriteBytes: UInt64?
    let energyJoules: Double?
    let idleWakeups: UInt64?
    let bundleIdentifier: String?
    let appBundlePath: String?
    let permissionLimited: Bool
    let canTerminate: Bool
    let terminationBlockReason: String?
}

enum ProcessTerminationMode: Equatable, Sendable {
    case graceful
    case force
}

struct ProcessTerminationTarget: Equatable, Sendable {
    let pid: Int32
    let name: String
    let expectedStartMicros: Int64?
}

enum ProcessTerminationResult: Equatable, Sendable {
    case signalSent(ProcessTerminationMode)
    case alreadyExited
    case permissionDenied
    case protectedProcess(String)
    case failed(String)
}

struct ProcessTerminator: Sendable {
    typealias SignalSender = @Sendable (Int32, Int32) -> Int32
    typealias StartMicrosReader = @Sendable (Int32) -> Int64?
    typealias ZombieChecker = @Sendable (Int32) -> Bool
    typealias AppTerminator = @MainActor @Sendable (Int32) -> Bool

    private let currentPID: Int32
    private let signalSender: SignalSender
    private let startMicrosReader: StartMicrosReader
    private let zombieChecker: ZombieChecker
    private let appTerminator: AppTerminator

    init(
        currentPID: Int32 = getpid(),
        signalSender: @escaping SignalSender = { pid, sig in
            Darwin.kill(pid, sig) == 0 ? 0 : errno
        },
        startMicrosReader: @escaping StartMicrosReader = ProcessInspector.readStartMicros(pid:),
        zombieChecker: @escaping ZombieChecker = ProcessInspector.isZombie(pid:),
        appTerminator: @escaping AppTerminator = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid),
                app.activationPolicy == .regular
            else { return false }
            return app.terminate()
        }
    ) {
        self.currentPID = currentPID
        self.signalSender = signalSender
        self.startMicrosReader = startMicrosReader
        self.zombieChecker = zombieChecker
        self.appTerminator = appTerminator
    }

    static let live = ProcessTerminator()

    func eligibility(pid: Int32) -> (allowed: Bool, reason: String?) {
        if pid <= 1 {
            return (false, "系统核心进程不可结束")
        }
        if pid == currentPID {
            return (false, "不能在此结束 MacTask 自身，请按 ⌘Q 退出")
        }
        let code = signalSender(pid, 0)
        if code == 0 {
            if zombieChecker(pid) {
                return (false, "该进程已退出")
            }
            return (true, nil)
        }
        switch code {
        case EPERM:
            return (false, "权限不足，无法结束系统或其他用户的进程")
        case ESRCH:
            return (false, "该进程已退出")
        default:
            return (false, "当前无法操作该进程（错误码 \(code)）")
        }
    }

    func isAlive(pid: Int32, expectedStartMicros: Int64?) -> Bool {
        guard pid > 1 else { return false }
        let code = signalSender(pid, 0)
        guard code == 0 || code == EPERM else { return false }
        if zombieChecker(pid) { return false }
        if let expectedStartMicros, let liveStart = startMicrosReader(pid), liveStart != expectedStartMicros {
            return false
        }
        return true
    }

    @MainActor
    func terminate(_ target: ProcessTerminationTarget, mode: ProcessTerminationMode) -> ProcessTerminationResult {
        if target.pid <= 1 {
            return .protectedProcess("系统核心进程不可结束")
        }
        if target.pid == currentPID {
            return .protectedProcess("不能在此结束 MacTask 自身，请按 ⌘Q 退出")
        }

        // 先做存在性与权限校验，再核对僵尸态与启动时间戳避免误判存活或 PID 复用误杀。
        let probeCode = signalSender(target.pid, 0)
        if probeCode == ESRCH { return .alreadyExited }
        if probeCode == EPERM { return .permissionDenied }
        if probeCode != 0 {
            return .failed(String(cString: strerror(probeCode)))
        }
        if zombieChecker(target.pid) {
            return .alreadyExited
        }

        if let expected = target.expectedStartMicros,
            let currentStart = startMicrosReader(target.pid),
            currentStart != expected
        {
            return .alreadyExited
        }

        if mode == .graceful, appTerminator(target.pid) {
            return .signalSent(.graceful)
        }

        let signal: Int32 = mode == .force ? SIGKILL : SIGTERM
        let code = signalSender(target.pid, signal)
        if code == 0 {
            return .signalSent(mode)
        }
        switch code {
        case ESRCH:
            return .alreadyExited
        case EPERM:
            return .permissionDenied
        default:
            return .failed(String(cString: strerror(code)))
        }
    }
}

struct StorageDetail: Equatable, Sendable {
    let entry: StorageEntry
    let createdAt: Date?
    let modifiedAt: Date?
    let directChildCount: Int?
}

enum InspectorFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) 秒" }
        let minutes = total / 60
        let secs = total % 60
        if minutes < 60 { return "\(minutes) 分 \(secs) 秒" }
        let hours = minutes / 60
        let mins = minutes % 60
        if hours < 24 { return "\(hours) 小时 \(mins) 分" }
        let days = hours / 24
        let remHours = hours % 24
        return "\(days) 天 \(remHours) 小时"
    }

    private static let appContentsMarkerUTF8: [UInt8] = Array(".app/Contents/".utf8)

    // 若可执行文件位于 *.app/Contents/... 内，在访达中定位 .app 包本体而不是内部二进制。
    // 使用纯 UTF-8 字节扫描替代 Foundation String.range(of:)，避免高频进程扫描中的 NSString 桥接与区域排序开销。
    static func revealPath(from executablePath: String) -> String {
        let utf8 = executablePath.utf8
        let marker = appContentsMarkerUTF8
        let markerCount = marker.count
        guard utf8.count >= markerCount else { return executablePath }
        let firstByte = marker[0]
        var cursor = utf8.startIndex
        let lastPossibleStart = utf8.index(utf8.endIndex, offsetBy: -markerCount)
        while cursor <= lastPossibleStart {
            if utf8[cursor] == firstByte {
                var matched = true
                var idx = utf8.index(after: cursor)
                for offset in 1..<markerCount {
                    if utf8[idx] != marker[offset] {
                        matched = false
                        break
                    }
                    utf8.formIndex(after: &idx)
                }
                if matched {
                    let appEnd = utf8.index(cursor, offsetBy: 4)
                    return String(executablePath[..<appEnd])
                }
            }
            if cursor == lastPossibleStart { break }
            utf8.formIndex(after: &cursor)
        }
        return executablePath
    }

    // 解析 sysctl KERN_PROCARGS2 返回的二进制布局：argc(Int32) + exec_path\0 + padding\0* + argv[0]\0...argv[argc-1]\0
    static func parseProcArgs2(_ data: Data, maxCharacters: Int = 512) -> String? {
        guard data.count > MemoryLayout<Int32>.size else { return nil }
        let argc = data.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc > 0, argc < 4096 else { return nil }

        let bytes = [UInt8](data)
        var cursor = MemoryLayout<Int32>.size
        // 跳过 exec_path 与后续 0 填充
        while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 32))
        var remaining = Int(argc)
        while cursor < bytes.count && remaining > 0 {
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
            let token = String(decoding: bytes[start..<cursor], as: UTF8.self)
            if !token.isEmpty {
                args.append(token)
            }
            remaining -= 1
            cursor += 1
        }
        guard !args.isEmpty else { return nil }
        let joined = args.joined(separator: " ")
        if joined.count > maxCharacters {
            return String(joined.prefix(maxCharacters)) + "…"
        }
        return joined
    }

    static func machTicksToSeconds(_ ticks: UInt64) -> TimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom > 0 else { return 0 }
        let nanos = Double(ticks) * Double(info.numer) / Double(info.denom)
        return nanos / 1_000_000_000
    }
}

enum ProcessInspector {
    @MainActor
    static func inspect(pid: Int32, fallbackName: String) -> ProcessDetail {
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        let executablePath: String? =
            pathLen > 0
            ? String(decoding: pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            : nil
        let revealPath = executablePath.map(InspectorFormat.revealPath(from:))

        var bsdInfo = proc_bsdinfo()
        let bsdOK =
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, Int32(MemoryLayout<proc_bsdinfo>.size))
            == Int32(MemoryLayout<proc_bsdinfo>.size)
        let parentPID: Int32? = bsdOK ? Int32(bsdInfo.pbi_ppid) : nil
        let parentName: String? = parentPID.flatMap { ppid -> String? in
            guard ppid > 0 else { return "kernel" }
            var buf = [CChar](repeating: 0, count: 256)
            let len = proc_name(ppid, &buf, 256)
            guard len > 0 else { return nil }
            return String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        let userName: String? = bsdOK ? lookupUserName(uid: bsdInfo.pbi_uid) : nil
        let startedAt: Date? =
            bsdOK && bsdInfo.pbi_start_tvsec > 0
            ? Date(timeIntervalSince1970: TimeInterval(bsdInfo.pbi_start_tvsec))
            : nil
        let startMicros: Int64? =
            bsdOK && bsdInfo.pbi_start_tvsec > 0
            ? Int64(bsdInfo.pbi_start_tvsec) * 1_000_000 + Int64(bsdInfo.pbi_start_tvusec)
            : nil

        var taskInfo = proc_taskinfo()
        let taskOK =
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, Int32(MemoryLayout<proc_taskinfo>.size))
            == Int32(MemoryLayout<proc_taskinfo>.size)
        let threadCount: Int32? = taskOK ? taskInfo.pti_threadnum : nil

        var rusage = rusage_info_v6()
        let rusageOK =
            withUnsafeMutableBytes(of: &rusage) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            } == 0
        let cpuTimeSeconds: TimeInterval? =
            rusageOK ? InspectorFormat.machTicksToSeconds(rusage.ri_user_time &+ rusage.ri_system_time) : nil
        let diskReadBytes: UInt64? = rusageOK ? rusage.ri_diskio_bytesread : nil
        let diskWriteBytes: UInt64? = rusageOK ? rusage.ri_diskio_byteswritten : nil
        let energyJoules: Double? =
            rusageOK ? Double(rusage.ri_energy_nj &+ rusage.ri_billed_energy) / 1_000_000_000.0 : nil
        let idleWakeups: UInt64? = rusageOK ? rusage.ri_pkg_idle_wkups : nil

        let runningApp = NSRunningApplication(processIdentifier: pid)
        let bundleIdentifier = runningApp?.bundleIdentifier
        let appBundlePath: String?
        if let path = revealPath, path.hasSuffix(".app") {
            appBundlePath = path
        } else if let urlPath = runningApp?.bundleURL?.path, urlPath.hasSuffix(".app") {
            appBundlePath = InspectorFormat.revealPath(from: urlPath)
        } else {
            appBundlePath = nil
        }

        let commandLine = readCommandLine(pid: pid)
        let architecture = detectArchitecture(pid: pid)
        let permissionLimited = executablePath == nil && !rusageOK && !taskOK
        let eligibility = ProcessTerminator.live.eligibility(pid: pid)

        return ProcessDetail(
            pid: pid,
            name: fallbackName,
            executablePath: executablePath,
            revealPath: revealPath,
            commandLine: commandLine,
            parentPID: parentPID,
            parentName: parentName,
            userName: userName,
            architecture: architecture,
            startedAt: startedAt,
            startMicros: startMicros,
            threadCount: threadCount,
            cpuTimeSeconds: cpuTimeSeconds,
            diskReadBytes: diskReadBytes,
            diskWriteBytes: diskWriteBytes,
            energyJoules: energyJoules,
            idleWakeups: idleWakeups,
            bundleIdentifier: bundleIdentifier,
            appBundlePath: appBundlePath,
            permissionLimited: permissionLimited,
            canTerminate: eligibility.allowed,
            terminationBlockReason: eligibility.reason
        )
    }

    static func readStartMicros(pid: Int32) -> Int64? {
        var bsdInfo = proc_bsdinfo()
        let ok =
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, Int32(MemoryLayout<proc_bsdinfo>.size))
            == Int32(MemoryLayout<proc_bsdinfo>.size)
        guard ok, bsdInfo.pbi_start_tvsec > 0 else { return nil }
        return Int64(bsdInfo.pbi_start_tvsec) * 1_000_000 + Int64(bsdInfo.pbi_start_tvusec)
    }

    static func isZombie(pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0,
            size >= MemoryLayout<kinfo_proc>.stride
        else { return false }
        return kp.kp_proc.p_stat == SZOMB
    }

    static func lookupUserName(uid: uid_t) -> String? {
        guard let pw = getpwuid(uid), let name = pw.pointee.pw_name else { return nil }
        return String(cString: name)
    }

    static func readCommandLine(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        var data = Data(count: min(size, 16_384))
        var actualSize = data.count
        let status = data.withUnsafeMutableBytes { raw in
            sysctl(&mib, 3, raw.baseAddress, &actualSize, nil, 0)
        }
        guard status == 0, actualSize > MemoryLayout<Int32>.size else { return nil }
        return InspectorFormat.parseProcArgs2(data.prefix(actualSize))
    }

    @MainActor
    static func detectArchitecture(pid: Int32) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        switch app.executableArchitecture {
        case NSBundleExecutableArchitectureARM64: return "Apple Silicon"
        case NSBundleExecutableArchitectureX86_64: return "Intel (Rosetta)"
        default: return nil
        }
    }
}

enum StorageInspector {
    static func inspect(_ entry: StorageEntry) -> StorageDetail {
        guard let path = entry.path else {
            return StorageDetail(entry: entry, createdAt: nil, modifiedAt: entry.modifiedAt, directChildCount: nil)
        }
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let childCount: Int?
        if entry.isDirectory && !entry.isPackage && !entry.accessDenied {
            if !entry.children.isEmpty {
                childCount = entry.children.count
            } else {
                childCount = (try? FileManager.default.contentsOfDirectory(atPath: path))?.count
            }
        } else {
            childCount = nil
        }
        return StorageDetail(
            entry: entry,
            createdAt: values?.creationDate,
            modifiedAt: values?.contentModificationDate ?? entry.modifiedAt,
            directChildCount: childCount
        )
    }
}
