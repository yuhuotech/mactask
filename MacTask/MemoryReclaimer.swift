import Darwin
import Dispatch
import Foundation

struct MemoryReclaimSnapshot: Equatable, Sendable {
    let usedBytes: UInt64
    let totalBytes: UInt64
    let freeBytes: UInt64
    let externalBytes: UInt64
    let purgeableBytes: UInt64
    let speculativeBytes: UInt64
    let compressorBytes: UInt64
    let swapouts: UInt64

    var reclaimableCacheBytes: UInt64 {
        externalBytes &+ purgeableBytes &+ speculativeBytes
    }

    var headroomBytes: UInt64 {
        freeBytes &+ reclaimableCacheBytes
    }

    var capacity: Capacity {
        Capacity(used: min(usedBytes, totalBytes), total: totalBytes)
    }
}

struct MemoryReclaimOutcome: Equatable, Sendable {
    enum StopReason: Equatable, Sendable {
        case pressureWarning
        case swapGuard
        case budgetReached
        case timeout
        case alreadyUnderPressure
        case cancelled
        case allocationFailed
    }

    enum Kind: Equatable, Sendable {
        case reclaimedUsed
        case refreshedCache
        case alreadyOptimal
        case skippedHighPressure
        case cancelled
    }

    let before: MemoryReclaimSnapshot
    let after: MemoryReclaimSnapshot
    let elapsedSeconds: TimeInterval
    let stopReason: StopReason

    var reclaimedUsedBytes: UInt64 {
        before.usedBytes > after.usedBytes ? before.usedBytes - after.usedBytes : 0
    }

    var reclaimedCacheBytes: UInt64 {
        before.reclaimableCacheBytes > after.reclaimableCacheBytes
            ? before.reclaimableCacheBytes - after.reclaimableCacheBytes
            : 0
    }

    var kind: Kind {
        if stopReason == .alreadyUnderPressure { return .skippedHighPressure }
        if stopReason == .cancelled { return .cancelled }
        if reclaimedUsedBytes >= 10 * 1_048_576 { return .reclaimedUsed }
        if reclaimedCacheBytes >= 32 * 1_048_576 { return .refreshedCache }
        return .alreadyOptimal
    }

    var pillText: String {
        switch kind {
        case .reclaimedUsed:
            return "已释放 \(reclaimedUsedBytes.memorySize)"
        case .refreshedCache:
            return "已清缓存 \(reclaimedCacheBytes.memorySize)"
        case .alreadyOptimal:
            return "内存已最佳"
        case .skippedHighPressure:
            return "系统压力偏高"
        case .cancelled:
            return "已取消释放"
        }
    }

    var deltaSummary: String? {
        switch kind {
        case .reclaimedUsed:
            return "\(before.usedBytes.memorySize) → \(after.usedBytes.memorySize)"
        case .refreshedCache:
            return "刷新文件与可清除缓存 \(reclaimedCacheBytes.memorySize)"
        case .alreadyOptimal:
            return "物理内存占用已接近下限"
        case .skippedHighPressure:
            return "建议结束高占用进程"
        case .cancelled:
            return nil
        }
    }

    var tooltipText: String {
        let elapsed = String(format: "%.1f 秒", max(0.1, elapsedSeconds))
        switch kind {
        case .skippedHighPressure:
            return "检测到系统当前内存压力偏高，已跳过安全压测，建议在下方结束高占用进程"
        case .cancelled:
            return "内存释放已取消，临时缓冲已全部归还系统"
        case .reclaimedUsed, .refreshedCache, .alreadyOptimal:
            var parts = [
                "物理占用 \(before.usedBytes.memorySize) → \(after.usedBytes.memorySize)"
            ]
            if reclaimedUsedBytes > 0 {
                parts.append("净释放 \(reclaimedUsedBytes.memorySize)")
            }
            if reclaimedCacheBytes >= 1_048_576 {
                parts.append("清理缓存 \(reclaimedCacheBytes.memorySize)")
            }
            parts.append("耗时 \(elapsed)")
            return parts.joined(separator: " · ")
        }
    }
}

protocol MemoryReclaimBackend: Sendable {
    func readSnapshot() -> MemoryReclaimSnapshot?
    func readPressureLevel() -> Int32
    func allocateAndTouch(bytes: UInt64) -> UInt?
    func deallocate(handle: UInt, bytes: UInt64)
    func releaseSelfAllocator()
    func sleep(milliseconds: UInt64)
}

final class LiveMemoryReclaimBackend: MemoryReclaimBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var sourceTriggered = false
    private let pageStride: Int

    init() {
        var pageSize: vm_size_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        if host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 {
            self.pageStride = Int(pageSize)
        } else {
            self.pageStride = 16_384
        }
    }

    func markPressureSourceTriggered() {
        lock.withLock { sourceTriggered = true }
    }

    func resetPressureSource() {
        lock.withLock { sourceTriggered = false }
    }

    func readSnapshot() -> MemoryReclaimSnapshot? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutableBytes(of: &vm) {
            host_statistics64(host, HOST_VM_INFO64, $0.bindMemory(to: integer_t.self).baseAddress, &count)
        }
        var pageSize: vm_size_t = 0
        guard status == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS,
            vm.internal_page_count >= vm.purgeable_count
        else { return nil }
        let ps = UInt64(pageSize)
        let app = UInt64(vm.internal_page_count - vm.purgeable_count)
        let used = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * ps
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0 else { return nil }
        return MemoryReclaimSnapshot(
            usedBytes: min(used, total),
            totalBytes: total,
            freeBytes: UInt64(vm.free_count) * ps,
            externalBytes: UInt64(vm.external_page_count) * ps,
            purgeableBytes: UInt64(vm.purgeable_count) * ps,
            speculativeBytes: UInt64(vm.speculative_count) * ps,
            compressorBytes: UInt64(vm.compressor_page_count) * ps,
            swapouts: vm.swapouts
        )
    }

    func readPressureLevel() -> Int32 {
        if lock.withLock({ sourceTriggered }) { return 2 }
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return 1
        }
        return level
    }

    func allocateAndTouch(bytes: UInt64) -> UInt? {
        guard bytes > 0, let size = vm_size_t(exactly: bytes) else { return nil }
        var address: vm_address_t = 0
        guard vm_allocate(mach_task_self_, &address, size, VM_FLAGS_ANYWHERE) == KERN_SUCCESS,
            let raw = UnsafeMutableRawPointer(bitPattern: UInt(address))
        else { return nil }

        // 每物理页写入 1 字节触发缺页映射，迫使内核回收可清除缓存与压缩冷页。
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let count = Int(size)
        var offset = 0
        while offset < count {
            ptr[offset] = UInt8(truncatingIfNeeded: (offset >> 14) ^ 0x5A)
            offset += pageStride
        }
        return UInt(address)
    }

    func deallocate(handle: UInt, bytes: UInt64) {
        guard let size = vm_size_t(exactly: bytes) else { return }
        _ = vm_deallocate(mach_task_self_, vm_address_t(handle), size)
    }

    func releaseSelfAllocator() {
        _ = malloc_zone_pressure_relief(nil, 0)
    }

    func sleep(milliseconds: UInt64) {
        usleep(useconds_t(milliseconds * 1_000))
    }
}

enum MemoryReclaimEngine {
    static let gib: UInt64 = 1_073_741_824
    static let mib: UInt64 = 1_048_576
    // 允许最多 2048 页 (~32 MB) 额外 swap 写入作为硬熔断，防止冲击 SSD。
    static let maxAdditionalSwapoutPages: UInt64 = 2_048

    static func targetBudget(for before: MemoryReclaimSnapshot) -> UInt64 {
        let extraNudge = min(2 * gib, before.totalBytes / 8)
        let desired = before.headroomBytes &+ extraNudge
        let cap = UInt64(Double(before.totalBytes) * 0.65)
        return min(desired, cap)
    }

    static func stepPolicy(headroomBytes: UInt64) -> (chunkBytes: UInt64, pauseMs: UInt64) {
        if headroomBytes >= 6 * gib {
            return (256 * mib, 6)
        }
        if headroomBytes >= 3 * gib {
            return (128 * mib, 10)
        }
        return (64 * mib, 15)
    }

    static func run(
        backend: MemoryReclaimBackend,
        timeoutSeconds: TimeInterval = 5.0,
        settleMs: UInt64 = 450,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        isCancelled: () -> Bool = { false },
        onProgress: (Double) -> Void = { _ in }
    ) -> MemoryReclaimOutcome? {
        guard let before = backend.readSnapshot() else { return nil }
        let start = now()
        onProgress(0.06)

        if backend.readPressureLevel() >= 2 {
            backend.releaseSelfAllocator()
            let after = backend.readSnapshot() ?? before
            onProgress(1.0)
            return MemoryReclaimOutcome(
                before: before,
                after: after,
                elapsedSeconds: max(0, now() - start),
                stopReason: .alreadyUnderPressure
            )
        }

        let budget = targetBudget(for: before)
        var blocks: [(handle: UInt, bytes: UInt64)] = []
        var allocated: UInt64 = 0
        var stopReason: MemoryReclaimOutcome.StopReason = .budgetReached

        func releaseAll() {
            for block in blocks {
                backend.deallocate(handle: block.handle, bytes: block.bytes)
            }
            blocks.removeAll()
            backend.releaseSelfAllocator()
        }
        defer { releaseAll() }

        while allocated < budget {
            if isCancelled() {
                stopReason = .cancelled
                break
            }
            if backend.readPressureLevel() >= 2 {
                stopReason = .pressureWarning
                break
            }
            if now() - start >= timeoutSeconds {
                stopReason = .timeout
                break
            }
            let current = backend.readSnapshot() ?? before
            if current.swapouts > before.swapouts &+ maxAdditionalSwapoutPages {
                stopReason = .swapGuard
                break
            }

            let policy = stepPolicy(headroomBytes: current.headroomBytes)
            let remaining = budget - allocated
            let chunk = min(policy.chunkBytes, remaining)
            guard let handle = backend.allocateAndTouch(bytes: chunk) else {
                stopReason = .allocationFailed
                break
            }
            blocks.append((handle, chunk))
            allocated &+= chunk

            let ratio = budget > 0 ? Double(allocated) / Double(budget) : 1.0
            onProgress(min(0.88, 0.08 + ratio * 0.80))
            backend.sleep(milliseconds: policy.pauseMs)
        }

        onProgress(0.92)
        releaseAll()

        if stopReason != .cancelled, settleMs > 0 {
            backend.sleep(milliseconds: settleMs)
        }
        let after = backend.readSnapshot() ?? before
        onProgress(1.0)

        return MemoryReclaimOutcome(
            before: before,
            after: after,
            elapsedSeconds: max(0, now() - start),
            stopReason: stopReason
        )
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    func get() -> Bool { lock.withLock { value } }
}

@MainActor
@Observable
final class MemoryReclaimer {
    enum State: Equatable {
        case idle
        case running(progress: Double)
        case finished(MemoryReclaimOutcome)
        case failed(String)
    }

    private(set) var state: State = .idle
    private let backendFactory: @Sendable () -> MemoryReclaimBackend
    private let resultDisplayDuration: Duration
    private let settleMs: UInt64
    private var cancelFlag: AtomicFlag?
    private var completionHandler: ((MemoryReclaimOutcome?) -> Void)?
    private var resetTask: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    init(
        backendFactory: @escaping @Sendable () -> MemoryReclaimBackend = { LiveMemoryReclaimBackend() },
        resultDisplayDuration: Duration = .seconds(6),
        settleMs: UInt64 = 450
    ) {
        self.backendFactory = backendFactory
        self.resultDisplayDuration = resultDisplayDuration
        self.settleMs = settleMs
    }

    func start(
        onStart: (() -> Void)? = nil,
        onComplete: @escaping (MemoryReclaimOutcome?) -> Void
    ) {
        guard !isRunning else { return }
        resetTask?.cancel()
        resetTask = nil

        let flag = AtomicFlag()
        cancelFlag = flag
        completionHandler = onComplete
        state = .running(progress: 0.06)
        onStart?()

        let factory = backendFactory
        let settle = settleMs

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let backend = factory()
            var pressureSource: DispatchSourceMemoryPressure?
            if let live = backend as? LiveMemoryReclaimBackend {
                live.resetPressureSource()
                let src = DispatchSource.makeMemoryPressureSource(
                    eventMask: [.warning, .critical],
                    queue: DispatchQueue.global(qos: .userInteractive)
                )
                src.setEventHandler { live.markPressureSourceTriggered() }
                src.resume()
                pressureSource = src
            }
            defer { pressureSource?.cancel() }

            let outcome = MemoryReclaimEngine.run(
                backend: backend,
                settleMs: settle,
                isCancelled: { flag.get() },
                onProgress: { value in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRunning else { return }
                        self.state = .running(progress: value)
                    }
                }
            )

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cancelFlag = nil
                let callback = self.completionHandler
                self.completionHandler = nil
                if let outcome {
                    if outcome.stopReason == .cancelled {
                        self.state = .idle
                    } else {
                        self.state = .finished(outcome)
                        self.scheduleAutoReset()
                    }
                } else {
                    self.state = .failed("无法读取系统内存状态")
                    self.scheduleAutoReset()
                }
                callback?(outcome)
            }
        }
    }

    func cancel() {
        cancelFlag?.set()
    }

    func dismissResult() {
        resetTask?.cancel()
        resetTask = nil
        if !isRunning {
            state = .idle
        }
    }

    private func scheduleAutoReset() {
        resetTask?.cancel()
        let duration = resultDisplayDuration
        resetTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard let self, !self.isRunning else { return }
            self.state = .idle
        }
    }
}
