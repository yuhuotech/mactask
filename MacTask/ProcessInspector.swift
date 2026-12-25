import AppKit
import Darwin
import Foundation

struct ProcessAppTarget: Equatable, Sendable {
    let name: String
    let bundlePath: String?
    let runningPID: Int32?
    let isCurrentApp: Bool

    var canSwitchExternally: Bool { !isCurrentApp }
}

enum ProcessAppOpenResult: Equatable, Sendable {
    case opened(String)
    case alreadyCurrentApp(String)
    case noAssociatedApp
    case failed(String)
}

struct RunningAppSnapshot: Equatable, Sendable {
    let pid: Int32
    let localizedName: String?
    let bundlePath: String?
    let isRegular: Bool

    @MainActor
    init(app: NSRunningApplication) {
        self.pid = app.processIdentifier
        self.localizedName = app.localizedName
        self.bundlePath = app.bundleURL?.path
        self.isRegular = app.activationPolicy == .regular
    }

    init(pid: Int32, localizedName: String?, bundlePath: String?, isRegular: Bool) {
        self.pid = pid
        self.localizedName = localizedName
        self.bundlePath = bundlePath
        self.isRegular = isRegular
    }
}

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
    let appTarget: ProcessAppTarget?
    let permissionLimited: Bool
    let canTerminate: Bool
    let terminationBlockReason: String?

    init(
        pid: Int32,
        name: String,
        executablePath: String?,
        revealPath: String?,
        commandLine: String?,
        parentPID: Int32?,
        parentName: String?,
        userName: String?,
        architecture: String?,
        startedAt: Date?,
        startMicros: Int64?,
        threadCount: Int32?,
        cpuTimeSeconds: TimeInterval?,
        diskReadBytes: UInt64?,
        diskWriteBytes: UInt64?,
        energyJoules: Double?,
        idleWakeups: UInt64?,
        bundleIdentifier: String?,
        appBundlePath: String?,
        appTarget: ProcessAppTarget? = nil,
        permissionLimited: Bool,
        canTerminate: Bool,
        terminationBlockReason: String?
    ) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
        self.revealPath = revealPath
        self.commandLine = commandLine
        self.parentPID = parentPID
        self.parentName = parentName
        self.userName = userName
        self.architecture = architecture
        self.startedAt = startedAt
        self.startMicros = startMicros
        self.threadCount = threadCount
        self.cpuTimeSeconds = cpuTimeSeconds
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.energyJoules = energyJoules
        self.idleWakeups = idleWakeups
        self.bundleIdentifier = bundleIdentifier
        self.appBundlePath = appBundlePath
        self.appTarget = appTarget
        self.permissionLimited = permissionLimited
        self.canTerminate = canTerminate
        self.terminationBlockReason = terminationBlockReason
    }
}

struct ProcessAppLauncher: Sendable {
    typealias RunningAppByPID = @MainActor @Sendable (Int32) -> RunningAppSnapshot?
    typealias RunningAppsProvider = @MainActor @Sendable () -> [RunningAppSnapshot]
    typealias ExecutablePathReader = @Sendable (Int32) -> String?
    typealias ParentPIDReader = @Sendable (Int32) -> Int32?
    typealias BundleLaunchableChecker = @Sendable (String) -> (launchable: Bool, displayName: String?)
    typealias AppActivator = @MainActor @Sendable (Int32) -> Bool
    typealias BundleOpener = @MainActor @Sendable (String, Int32?) async -> String?

    private static let maxParentDepth = 8
    private static let nonLaunchableSystemPrefixes = [
        "/System/Library/PrivateFrameworks/",
        "/System/Library/Frameworks/",
        "/System/Library/CoreServices/",
    ]

    private let currentPID: Int32
    private let runningAppByPID: RunningAppByPID
    private let runningAppsProvider: RunningAppsProvider
    private let executablePathReader: ExecutablePathReader
    private let parentPIDReader: ParentPIDReader
    private let bundleLaunchableChecker: BundleLaunchableChecker
    private let appActivator: AppActivator
    private let bundleOpener: BundleOpener

    init(
        currentPID: Int32 = getpid(),
        runningAppByPID: @escaping RunningAppByPID = { pid in
            NSRunningApplication(processIdentifier: pid).map(RunningAppSnapshot.init(app:))
        },
        runningAppsProvider: @escaping RunningAppsProvider = {
            NSWorkspace.shared.runningApplications.map(RunningAppSnapshot.init(app:))
        },
        executablePathReader: @escaping ExecutablePathReader = ProcessInspector.readExecutablePath(pid:),
        parentPIDReader: @escaping ParentPIDReader = ProcessInspector.readParentPID(pid:),
        bundleLaunchableChecker: @escaping BundleLaunchableChecker = ProcessAppLauncher.isLaunchableAppBundle(at:),
        appActivator: @escaping AppActivator = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            let currentApp: NSApplication? = NSApp
            currentApp?.yieldActivation(to: app)
            return app.activate(options: [])
        },
        bundleOpener: @escaping BundleOpener = { bundlePath, runningPID in
            if let runningPID, let app = NSRunningApplication(processIdentifier: runningPID) {
                let currentApp: NSApplication? = NSApp
                currentApp?.yieldActivation(to: app)
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                _ = try await NSWorkspace.shared.openApplication(
                    at: URL(fileURLWithPath: bundlePath), configuration: config)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    ) {
        self.currentPID = currentPID
        self.runningAppByPID = runningAppByPID
        self.runningAppsProvider = runningAppsProvider
        self.executablePathReader = executablePathReader
        self.parentPIDReader = parentPIDReader
        self.bundleLaunchableChecker = bundleLaunchableChecker
        self.appActivator = appActivator
        self.bundleOpener = bundleOpener
    }

    static let live = ProcessAppLauncher()

    static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func isTruthyPlistFlag(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lowered == "1" || lowered == "true" || lowered == "yes"
        }
        return false
    }

    static func isLaunchableAppBundle(at path: String) -> (launchable: Bool, displayName: String?) {
        let normalized = normalizePath(path)
        guard normalized.hasSuffix(".app") else { return (false, nil) }
        if nonLaunchableSystemPrefixes.contains(where: { normalized.hasPrefix($0) }) {
            return (false, nil)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else {
            return (false, nil)
        }
        let info = Bundle(path: normalized)?.infoDictionary
        if isTruthyPlistFlag(info?["LSBackgroundOnly"]) || isTruthyPlistFlag(info?["LSUIElement"]) {
            return (false, nil)
        }
        let displayName =
            nonEmpty(info?["CFBundleDisplayName"] as? String)
            ?? nonEmpty(info?["CFBundleName"] as? String)
            ?? URL(fileURLWithPath: normalized).deletingPathExtension().lastPathComponent
        return (true, displayName)
    }

    @MainActor
    func resolveTarget(
        pid: Int32,
        executablePath: String? = nil,
        appBundlePath: String? = nil
    ) -> ProcessAppTarget? {
        guard pid > 1 else { return nil }

        // 1. 进程本身就是带常规窗口的桌面应用。
        let directApp = runningAppByPID(pid)
        if let directApp, directApp.isRegular {
            return makeTarget(from: directApp)
        }

        // 2. Helper / 渲染子进程位于某 *.app/Contents/... 下，优先匹配正在运行的顶层宿主应用。
        let candidateBundlePath = resolveCandidateBundlePath(
            pid: pid, executablePath: executablePath, appBundlePath: appBundlePath, directApp: directApp)
        if let candidateBundlePath {
            let normalizedCandidate = Self.normalizePath(candidateBundlePath)
            if let host = runningAppsProvider().first(where: { app in
                guard app.isRegular, let appPath = app.bundlePath else { return false }
                let topPath = InspectorFormat.revealPath(from: appPath)
                return Self.normalizePath(topPath) == normalizedCandidate
            }) {
                return makeTarget(from: host)
            }
        }

        // 3. 命令行/工具子进程沿父进程链向上查找最近的常规桌面宿主（如终端或 IDE）。
        var cursor = pid
        var visited: Set<Int32> = [pid]
        for _ in 0..<Self.maxParentDepth {
            guard let ppid = parentPIDReader(cursor), ppid > 1, visited.insert(ppid).inserted else {
                break
            }
            if let ancestor = runningAppByPID(ppid), ancestor.isRegular {
                return makeTarget(from: ancestor)
            }
            cursor = ppid
        }

        // 4. 未在运行列表中匹配到时，若属于可独立打开的常规 .app 包则允许通过 Launch Services 打开。
        if let candidateBundlePath {
            let check = bundleLaunchableChecker(candidateBundlePath)
            if check.launchable {
                let fallback = URL(fileURLWithPath: candidateBundlePath).deletingPathExtension().lastPathComponent
                return ProcessAppTarget(
                    name: Self.nonEmpty(check.displayName) ?? fallback,
                    bundlePath: Self.normalizePath(candidateBundlePath),
                    runningPID: nil,
                    isCurrentApp: false
                )
            }
        }

        return nil
    }

    @MainActor
    func open(_ target: ProcessAppTarget) async -> ProcessAppOpenResult {
        if target.isCurrentApp {
            return .alreadyCurrentApp(target.name)
        }
        // 优先走 openApplication(at:) 以触发 reopen（可恢复最小化或已关闭全部窗口的应用）；失败时回退至直接激活。
        if let bundlePath = target.bundlePath {
            if let error = await bundleOpener(bundlePath, target.runningPID) {
                if let pid = target.runningPID, appActivator(pid) {
                    return .opened(target.name)
                }
                return .failed(error)
            }
            return .opened(target.name)
        }
        if let pid = target.runningPID {
            return appActivator(pid) ? .opened(target.name) : .failed("无法激活该应用窗口")
        }
        return .noAssociatedApp
    }

    @MainActor
    func openProcess(
        pid: Int32,
        executablePath: String? = nil,
        appBundlePath: String? = nil
    ) async -> ProcessAppOpenResult {
        guard
            let target = resolveTarget(
                pid: pid, executablePath: executablePath, appBundlePath: appBundlePath)
        else {
            return .noAssociatedApp
        }
        return await open(target)
    }

    private func resolveCandidateBundlePath(
        pid: Int32,
        executablePath: String?,
        appBundlePath: String?,
        directApp: RunningAppSnapshot?
    ) -> String? {
        if let appBundlePath {
            let revealed = InspectorFormat.revealPath(from: appBundlePath)
            if revealed.hasSuffix(".app") { return revealed }
        }
        if let exe = executablePath ?? executablePathReader(pid) {
            let revealed = InspectorFormat.revealPath(from: exe)
            if revealed.hasSuffix(".app") { return revealed }
        }
        if let directBundle = directApp?.bundlePath {
            let revealed = InspectorFormat.revealPath(from: directBundle)
            if revealed.hasSuffix(".app") { return revealed }
        }
        return nil
    }

    private func makeTarget(from app: RunningAppSnapshot) -> ProcessAppTarget {
        let normalizedBundle = app.bundlePath.map {
            Self.normalizePath(InspectorFormat.revealPath(from: $0))
        }
        let fallbackName =
            normalizedBundle.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            ?? "PID \(app.pid)"
        return ProcessAppTarget(
            name: Self.nonEmpty(app.localizedName) ?? fallbackName,
            bundlePath: normalizedBundle,
            runningPID: app.pid,
            isCurrentApp: app.pid == currentPID
        )
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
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
        let executablePath = readExecutablePath(pid: pid)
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
        let appTarget = ProcessAppLauncher.live.resolveTarget(
            pid: pid, executablePath: executablePath, appBundlePath: appBundlePath)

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
            appTarget: appTarget,
            permissionLimited: permissionLimited,
            canTerminate: eligibility.allowed,
            terminationBlockReason: eligibility.reason
        )
    }

    static func readExecutablePath(pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        guard pathLen > 0 else { return nil }
        return String(decoding: pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func readParentPID(pid: Int32) -> Int32? {
        guard pid > 1 else { return nil }
        var bsdInfo = proc_bsdinfo()
        let ok =
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, Int32(MemoryLayout<proc_bsdinfo>.size))
            == Int32(MemoryLayout<proc_bsdinfo>.size)
        guard ok, bsdInfo.pbi_ppid > 0 else { return nil }
        return Int32(bsdInfo.pbi_ppid)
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
