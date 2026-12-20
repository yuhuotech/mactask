import AppKit
import Darwin
import Foundation

enum NetworkScope: String, CaseIterable, Equatable, Sendable {
    case external = "排除本地回环"
    case all = "全部含回环"

    var nettopArguments: [String] {
        var args = ["-P", "-L", "0", "-s", "2"]
        if self == .external {
            // external 涵盖物理网卡，undefined 涵盖 TUN/VPN（如 Clash Verge utun），两者叠加即可排除 lo0 回环同时看见走代理的真实应用。
            args.append(contentsOf: ["-t", "external", "-t", "undefined"])
        }
        args.append(contentsOf: ["-J", "bytes_in,bytes_out", "-x", "-n", "-d"])
        return args
    }
}

enum NetworkColumn: String, CaseIterable, Equatable, Sendable {
    case name = "应用名称"
    case download = "实时下载"
    case upload = "实时上传"
    case total = "总网速"
    case session = "本次累计"
    case pid = "PID"
}

struct NetworkOrder: Equatable, Sendable {
    var column: NetworkColumn = .total
    var ascending = false

    mutating func toggle(_ target: NetworkColumn) {
        if column == target {
            ascending.toggle()
        } else {
            column = target
            ascending = target == .name || target == .pid
        }
    }

    func precedes(_ lhs: ProcessNetworkRow, _ rhs: ProcessNetworkRow) -> Bool {
        func compare<T: Comparable>(_ a: T, _ b: T) -> Bool {
            if a != b { return ascending ? a < b : a > b }
            if lhs.totalRate != rhs.totalRate { return lhs.totalRate > rhs.totalRate }
            if lhs.sessionTotal != rhs.sessionTotal { return lhs.sessionTotal > rhs.sessionTotal }
            return lhs.pid < rhs.pid
        }
        switch column {
        case .total: return compare(lhs.totalRate, rhs.totalRate)
        case .download: return compare(lhs.downloadRate, rhs.downloadRate)
        case .upload: return compare(lhs.uploadRate, rhs.uploadRate)
        case .session: return compare(lhs.sessionTotal, rhs.sessionTotal)
        case .name: return compare(lhs.name.lowercased(), rhs.name.lowercased())
        case .pid: return compare(lhs.pid, rhs.pid)
        }
    }
}

struct ProcessNetworkRow: Identifiable, Equatable, Sendable {
    let pid: Int32
    let processID: ProcessID?
    let name: String
    let downloadRate: Double
    let uploadRate: Double
    let sessionDownload: UInt64
    let sessionUpload: UInt64

    var id: Int32 { pid }
    var totalRate: Double { downloadRate + uploadRate }
    var sessionTotal: UInt64 { sessionDownload &+ sessionUpload }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(term) || String(pid).contains(term)
    }

    // 当单进程吞吐远超物理网卡（en*）总网速时，说明包含虚拟隧道（如 utun）内部流量或环路。
    func isLikelyVirtualTraffic(physicalTotalRate: Double?) -> Bool {
        guard let physicalTotalRate else { return false }
        let floorBytesPerSec: Double = 512 * 1024
        return totalRate >= floorBytesPerSec && totalRate > max(physicalTotalRate * 2.5, floorBytesPerSec)
    }
}

struct NettopEntry: Equatable, Sendable {
    let pid: Int32
    let rawName: String
    let bytesIn: UInt64
    let bytesOut: UInt64
}

enum NettopParser {
    static func isHeaderLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix(",bytes_in,bytes_out")
    }

    static func parseDataLine(_ line: String) -> NettopEntry? {
        var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHeaderLine(trimmed) else { return nil }
        if trimmed.hasSuffix(",") {
            trimmed.removeLast()
        }
        // 从右向左拆出最后两列 bytes_in,bytes_out，兼容进程名自身包含逗号的场景。
        guard let lastComma = trimmed.lastIndex(of: ",") else { return nil }
        let outSlice = trimmed[trimmed.index(after: lastComma)...]
        let beforeOut = trimmed[..<lastComma]
        guard let prevComma = beforeOut.lastIndex(of: ",") else { return nil }
        let inSlice = beforeOut[beforeOut.index(after: prevComma)...]
        let processToken = String(beforeOut[..<prevComma])

        guard let dot = processToken.lastIndex(of: ".") else { return nil }
        let rawName = String(processToken[..<dot]).trimmingCharacters(in: .whitespaces)
        let pidString = String(processToken[processToken.index(after: dot)...])
        guard !rawName.isEmpty, let pid = Int32(pidString), pid > 0 else { return nil }
        guard let bytesIn = UInt64(inSlice), let bytesOut = UInt64(outSlice) else { return nil }
        return NettopEntry(pid: pid, rawName: rawName, bytesIn: bytesIn, bytesOut: bytesOut)
    }

    static func resolveProcessName(pid: Int32, fallback: String) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, 256)
        guard length > 0 else { return fallback }
        let resolved = String(
            decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self
        )
        return resolved.isEmpty ? fallback : resolved
    }
}

struct NettopFrameProcessor: Sendable {
    private struct SessionTotal: Sendable {
        var start: Int64?
        var download: UInt64
        var upload: UInt64
    }

    private(set) var frameCount = 0
    private var lastFrameUptime: TimeInterval?
    private var sessionTotals: [Int32: SessionTotal] = [:]

    var trackedSessionCount: Int { sessionTotals.count }

    mutating func reset() {
        frameCount = 0
        lastFrameUptime = nil
        sessionTotals.removeAll(keepingCapacity: true)
    }

    // nettop -d 首帧返回进程启动以来的累计字节，仅用于建立基线；第 2 帧起才是真实区间增量。
    mutating func consumeFrame(
        _ entries: [NettopEntry],
        uptime: TimeInterval,
        knownProcesses: [Int32: (id: ProcessID, name: String)],
        nameResolver: (Int32, String) -> String = NettopParser.resolveProcessName
    ) -> [ProcessNetworkRow] {
        frameCount += 1
        let isBaseline = frameCount == 1
        let elapsed: TimeInterval
        if let last = lastFrameUptime, uptime > last {
            elapsed = max(0.5, uptime - last)
        } else {
            elapsed = 2.0
        }
        lastFrameUptime = uptime

        var seenPIDs = Set<Int32>(minimumCapacity: entries.count)
        var rows: [ProcessNetworkRow] = []
        rows.reserveCapacity(entries.count)
        for entry in entries {
            seenPIDs.insert(entry.pid)
            let deltaIn: UInt64 = isBaseline ? 0 : entry.bytesIn
            let deltaOut: UInt64 = isBaseline ? 0 : entry.bytesOut

            let known = knownProcesses[entry.pid]
            var totals = sessionTotals[entry.pid] ?? SessionTotal(start: known?.id.start, download: 0, upload: 0)
            if let prevStart = totals.start, let curStart = known?.id.start, prevStart != curStart {
                // PID 已被新进程复用，重置本次会话累计流量防止沿用旧进程统计。
                totals = SessionTotal(start: curStart, download: 0, upload: 0)
            } else if totals.start == nil, let curStart = known?.id.start {
                totals.start = curStart
            }
            totals.download &+= deltaIn
            totals.upload &+= deltaOut
            sessionTotals[entry.pid] = totals

            let displayName = known?.name ?? nameResolver(entry.pid, entry.rawName)
            rows.append(
                ProcessNetworkRow(
                    pid: entry.pid,
                    processID: known?.id,
                    name: displayName,
                    downloadRate: Double(deltaIn) / elapsed,
                    uploadRate: Double(deltaOut) / elapsed,
                    sessionDownload: totals.download,
                    sessionUpload: totals.upload
                )
            )
        }
        // 清理已退出进程的会话累计条目，避免长时间驻留无界增长。
        sessionTotals = sessionTotals.filter { pid, _ in
            seenPIDs.contains(pid) || knownProcesses[pid] != nil
        }
        return rows
    }
}

protocol NettopLineStreamFactory: Sendable {
    func streamLines(scope: NetworkScope) -> AsyncThrowingStream<String, Error>
}

private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func appendAndExtractLines(_ chunk: Data) -> [String] {
        lock.withLock {
            data.append(chunk)
            var extracted: [String] = []
            while let newline = data.firstIndex(of: 0x0A) {
                let lineData = data[..<newline]
                extracted.append(String(decoding: lineData, as: UTF8.self))
                data.removeSubrange(...newline)
            }
            return extracted
        }
    }

    func flushRemaining() -> String? {
        lock.withLock {
            guard !data.isEmpty else { return nil }
            let trailing = String(decoding: data, as: UTF8.self)
            data.removeAll(keepingCapacity: false)
            return trailing
        }
    }
}

struct LiveNettopLineStreamFactory: NettopLineStreamFactory {
    private final class StreamLifecycle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var eofReached = false
        private var terminated = false
        private var exitError: Error?
        private var finished = false

        func markCancelled() {
            lock.withLock {
                cancelled = true
                finished = true
            }
        }

        // 返回是否应立刻结束流，以及需要抛出的错误（若有）。
        func markEOF() -> (shouldFinish: Bool, error: Error?) {
            lock.withLock {
                eofReached = true
                guard terminated, !finished else { return (false, nil) }
                finished = true
                return (true, exitError)
            }
        }

        func markTerminated(error: Error?) -> (shouldFinish: Bool, error: Error?) {
            lock.withLock {
                terminated = true
                if !cancelled {
                    exitError = error
                }
                guard !finished else { return (false, nil) }
                if let activeError = exitError {
                    finished = true
                    return (true, activeError)
                }
                if eofReached {
                    finished = true
                    return (true, nil)
                }
                return (false, nil)
            }
        }
    }

    private let scriptPath: String
    private let nettopPath: String

    init(scriptPath: String = "/usr/bin/script", nettopPath: String = "/usr/bin/nettop") {
        self.scriptPath = scriptPath
        self.nettopPath = nettopPath
    }

    func streamLines(scope: NetworkScope) -> AsyncThrowingStream<String, Error> {
        let arguments = ["-q", "/dev/null", nettopPath] + scope.nettopArguments
        let scriptPath = self.scriptPath
        return AsyncThrowingStream { continuation in
            // 通过 macOS 内置 /usr/bin/script 为 nettop 分配带控制终端的 PTY：
            // 1) 让 nettop 保持行缓冲（首帧 ~20ms，无需等待块缓冲）；
            // 2) 当本应用正常退出、关闭 Pipe 甚至意外崩溃/被强杀时，script 立即关闭 PTY 主端，内核自动 SIGHUP 终止 nettop，杜绝孤儿进程飙 CPU。
            let process = Process()
            process.executableURL = URL(fileURLWithPath: scriptPath)
            process.arguments = arguments

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                try? stdinPipe.fileHandleForReading.close()
                try? stdinPipe.fileHandleForWriting.close()
                try? stdoutPipe.fileHandleForReading.close()
                try? stdoutPipe.fileHandleForWriting.close()
                continuation.finish(throwing: error)
                return
            }

            // 子进程已继承读/写端，父进程仅保留 stdout 读端与 stdin 写端（保持写端存活直至停止）。
            try? stdinPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()

            let readHandle = stdoutPipe.fileHandleForReading
            let writeHandle = stdinPipe.fileHandleForWriting
            let fd = readHandle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            let lifecycle = StreamLifecycle()
            let buffer = LineBuffer()
            // 仅在 process.run() 成功后创建并立即 resume DispatchSource，杜绝挂起态取消释放导致 libdispatch 断言崩溃。
            let source = DispatchSource.makeReadSource(
                fileDescriptor: fd,
                queue: DispatchQueue.global(qos: .utility)
            )

            source.setEventHandler {
                var chunk = [UInt8](repeating: 0, count: 8192)
                while true {
                    let count = Darwin.read(fd, &chunk, chunk.count)
                    if count > 0 {
                        let data = Data(chunk[0..<count])
                        for line in buffer.appendAndExtractLines(data) {
                            continuation.yield(line)
                        }
                        continue
                    }
                    if count < 0 {
                        if errno == EINTR { continue }
                        if errno == EAGAIN { return }
                    }
                    if let trailing = buffer.flushRemaining(), !trailing.isEmpty {
                        continuation.yield(trailing)
                    }
                    source.cancel()
                    let outcome = lifecycle.markEOF()
                    if outcome.shouldFinish {
                        if let error = outcome.error {
                            continuation.finish(throwing: error)
                        } else {
                            continuation.finish()
                        }
                    }
                    return
                }
            }
            source.setCancelHandler {
                try? readHandle.close()
            }
            // 先于 terminationHandler / onTermination 恢复 DispatchSource，确保任何路径的 source.cancel() 绝不会命中挂起态。
            source.resume()

            process.terminationHandler = { proc in
                let failedExit = proc.terminationReason == .exit && proc.terminationStatus != 0
                let crashedBySignal = proc.terminationReason == .uncaughtSignal
                let exitError: Error?
                if failedExit || crashedBySignal {
                    let detail =
                        crashedBySignal
                        ? "nettop 异常终止（信号 \(proc.terminationStatus)）"
                        : "nettop 退出（状态码 \(proc.terminationStatus)）"
                    exitError = NSError(
                        domain: "MacTask.Nettop",
                        code: Int(proc.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: detail]
                    )
                } else {
                    exitError = nil
                }
                let outcome = lifecycle.markTerminated(error: exitError)
                if outcome.shouldFinish {
                    source.cancel()
                    if let error = outcome.error {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            }

            continuation.onTermination = { _ in
                lifecycle.markCancelled()
                try? writeHandle.close()
                if process.isRunning {
                    process.terminate()
                }
                source.cancel()
            }
        }
    }
}

@MainActor
@Observable
final class ProcessNetworkMonitor {
    private(set) var rows: [ProcessNetworkRow] = []
    private(set) var running = false
    private(set) var warmingUp = false
    private(set) var error: String?
    private(set) var updatedAt: Date?
    var scope: NetworkScope = .external {
        didSet {
            guard scope != oldValue, running else { return }
            restart()
        }
    }
    var order = NetworkOrder()

    @ObservationIgnored private let streamFactory: NettopLineStreamFactory
    @ObservationIgnored private let knownProcessesProvider: @MainActor () -> [Int32: (id: ProcessID, name: String)]
    @ObservationIgnored private let uptimeProvider: @Sendable () -> TimeInterval
    @ObservationIgnored private let flushDelay: Duration
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored nonisolated(unsafe) private var terminateObserver: NSObjectProtocol?
    @ObservationIgnored private var processor = NettopFrameProcessor()
    @ObservationIgnored nonisolated(unsafe) private var streamTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var pendingEntries: [NettopEntry] = []
    @ObservationIgnored private var hasOpenFrame = false

    init(
        streamFactory: NettopLineStreamFactory = LiveNettopLineStreamFactory(),
        knownProcessesProvider: @escaping @MainActor () -> [Int32: (id: ProcessID, name: String)] = { [:] },
        uptimeProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        flushDelay: Duration = .milliseconds(160),
        notificationCenter: NotificationCenter = .default
    ) {
        self.streamFactory = streamFactory
        self.knownProcessesProvider = knownProcessesProvider
        self.uptimeProvider = uptimeProvider
        self.flushDelay = flushDelay
        self.notificationCenter = notificationCenter
        self.terminateObserver = notificationCenter.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    deinit {
        if let terminateObserver {
            notificationCenter.removeObserver(terminateObserver)
        }
        streamTask?.cancel()
        flushTask?.cancel()
    }

    func filtered(query: String) -> [ProcessNetworkRow] {
        rows.filter { $0.matches(query) }.sorted(by: order.precedes)
    }

    func start() {
        guard !running else { return }
        running = true
        warmingUp = true
        error = nil
        processor.reset()
        pendingEntries.removeAll(keepingCapacity: true)
        hasOpenFrame = false
        launchStream()
    }

    func stop() {
        running = false
        warmingUp = false
        streamTask?.cancel()
        streamTask = nil
        flushTask?.cancel()
        flushTask = nil
        pendingEntries.removeAll(keepingCapacity: false)
        hasOpenFrame = false
    }

    func restart() {
        stop()
        rows = []
        updatedAt = nil
        start()
    }

    private func launchStream() {
        let currentScope = scope
        let stream = streamFactory.streamLines(scope: currentScope)
        streamTask = Task { [weak self] in
            do {
                for try await line in stream {
                    guard !Task.isCancelled, let self else { return }
                    self.handleLine(line)
                }
                guard !Task.isCancelled, let self else { return }
                self.flushPendingFrame()
                self.running = false
                self.warmingUp = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.running = false
                self.warmingUp = false
                self.error = error.localizedDescription
            }
        }
    }

    private func handleLine(_ line: String) {
        if NettopParser.isHeaderLine(line) {
            if hasOpenFrame {
                flushPendingFrame()
            }
            hasOpenFrame = true
            pendingEntries.removeAll(keepingCapacity: true)
            scheduleIdleFlush()
            return
        }
        guard hasOpenFrame, let entry = NettopParser.parseDataLine(line) else { return }
        pendingEntries.append(entry)
        scheduleIdleFlush()
    }

    private func scheduleIdleFlush() {
        flushTask?.cancel()
        let delay = flushDelay
        flushTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            self?.flushPendingFrame()
        }
    }

    private func flushPendingFrame() {
        flushTask?.cancel()
        flushTask = nil
        guard hasOpenFrame else { return }
        hasOpenFrame = false
        let entries = pendingEntries
        pendingEntries.removeAll(keepingCapacity: true)
        let known = knownProcessesProvider()
        let nextRows = processor.consumeFrame(entries, uptime: uptimeProvider(), knownProcesses: known)
        rows = nextRows
        warmingUp = processor.frameCount < 2
        updatedAt = Date()
        error = nil
    }
}

func formattedTrafficBytes(_ bytes: UInt64) -> String {
    if bytes == 0 { return "0 B" }
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024 && unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    let digits = unit == 0 || value >= 100 ? 0 : 1
    return String(format: "%.*f %@", digits, value, units[unit])
}
