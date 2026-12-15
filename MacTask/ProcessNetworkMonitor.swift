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
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHeaderLine(trimmed) else { return nil }
        let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }

        let processToken = String(parts[0])
        guard let dot = processToken.lastIndex(of: ".") else { return nil }
        let rawName = String(processToken[..<dot]).trimmingCharacters(in: .whitespaces)
        let pidString = String(processToken[processToken.index(after: dot)...])
        guard !rawName.isEmpty, let pid = Int32(pidString), pid > 0 else { return nil }
        guard let bytesIn = UInt64(parts[1]), let bytesOut = UInt64(parts[2]) else { return nil }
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
    private(set) var frameCount = 0
    private var lastFrameUptime: TimeInterval?
    private var sessionTotals: [Int32: (download: UInt64, upload: UInt64)] = [:]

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

        var rows: [ProcessNetworkRow] = []
        rows.reserveCapacity(entries.count)
        for entry in entries {
            let deltaIn: UInt64 = isBaseline ? 0 : entry.bytesIn
            let deltaOut: UInt64 = isBaseline ? 0 : entry.bytesOut

            var totals = sessionTotals[entry.pid] ?? (0, 0)
            totals.download &+= deltaIn
            totals.upload &+= deltaOut
            sessionTotals[entry.pid] = totals

            let known = knownProcesses[entry.pid]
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
    func streamLines(scope: NetworkScope) -> AsyncThrowingStream<String, Error> {
        let arguments = ["-q", "/dev/null", "/usr/bin/nettop"] + scope.nettopArguments
        return AsyncThrowingStream { continuation in
            // 通过 macOS 内置 /usr/bin/script 为 nettop 分配带控制终端的 PTY：
            // 1) 让 nettop 保持行缓冲（首帧 ~20ms，无需等待块缓冲）；
            // 2) 当本应用正常退出、关闭 Pipe 甚至意外崩溃/被强杀时，script 立即关闭 PTY 主端，内核自动 SIGHUP 终止 nettop，杜绝孤儿进程飙 CPU。
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            process.arguments = arguments

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            let readHandle = stdoutPipe.fileHandleForReading
            let writeHandle = stdinPipe.fileHandleForWriting
            let fd = readHandle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            let buffer = LineBuffer()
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
                    if count < 0 && (errno == EAGAIN || errno == EINTR) {
                        return
                    }
                    if let trailing = buffer.flushRemaining(), !trailing.isEmpty {
                        continuation.yield(trailing)
                    }
                    source.cancel()
                    continuation.finish()
                    return
                }
            }
            source.setCancelHandler {
                try? readHandle.close()
            }

            process.terminationHandler = { proc in
                if proc.terminationStatus != 0 && proc.terminationReason == .exit {
                    source.cancel()
                    continuation.finish(
                        throwing: NSError(
                            domain: "MacTask.Nettop",
                            code: Int(proc.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: "nettop 退出（状态码 \(proc.terminationStatus)）"]
                        )
                    )
                }
            }

            continuation.onTermination = { _ in
                try? writeHandle.close()
                if process.isRunning {
                    process.terminate()
                }
                source.cancel()
            }

            do {
                try process.run()
                // 子进程已继承读/写端，父进程仅保留 stdout 读端与 stdin 写端（保持写端存活直至停止）。
                try? stdinPipe.fileHandleForReading.close()
                try? stdoutPipe.fileHandleForWriting.close()
                source.resume()
            } catch {
                try? writeHandle.close()
                source.cancel()
                continuation.finish(throwing: error)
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
