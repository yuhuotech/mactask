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
    let threadCount: Int32?
    let cpuTimeSeconds: TimeInterval?
    let diskReadBytes: UInt64?
    let diskWriteBytes: UInt64?
    let permissionLimited: Bool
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

    // 若可执行文件位于 *.app/Contents/... 内，在访达中定位 .app 包本体而不是内部二进制。
    static func revealPath(from executablePath: String) -> String {
        guard let range = executablePath.range(of: ".app/Contents/") else {
            return executablePath
        }
        return String(executablePath[..<range.lowerBound]) + ".app"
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

        var taskInfo = proc_taskinfo()
        let taskOK =
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, Int32(MemoryLayout<proc_taskinfo>.size))
            == Int32(MemoryLayout<proc_taskinfo>.size)
        let threadCount: Int32? = taskOK ? taskInfo.pti_threadnum : nil

        var rusage = rusage_info_v4()
        let rusageOK =
            withUnsafeMutableBytes(of: &rusage) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            } == 0
        let cpuTimeSeconds: TimeInterval? =
            rusageOK ? InspectorFormat.machTicksToSeconds(rusage.ri_user_time &+ rusage.ri_system_time) : nil
        let diskReadBytes: UInt64? = rusageOK ? rusage.ri_diskio_bytesread : nil
        let diskWriteBytes: UInt64? = rusageOK ? rusage.ri_diskio_byteswritten : nil

        let commandLine = readCommandLine(pid: pid)
        let architecture = detectArchitecture(pid: pid)
        let permissionLimited = executablePath == nil && !rusageOK && !taskOK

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
            threadCount: threadCount,
            cpuTimeSeconds: cpuTimeSeconds,
            diskReadBytes: diskReadBytes,
            diskWriteBytes: diskWriteBytes,
            permissionLimited: permissionLimited
        )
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
