import Foundation

struct Capacity: Sendable {
    let used: UInt64
    let total: UInt64

    var remaining: UInt64 { total - used }
    var ratio: Double { Double(used) / Double(total) }
}

struct CPUTicks: Sendable {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    func percent(since old: CPUTicks) -> Double? {
        // Mach 的每个累积计数器都可能独立回绕。
        let busy = UInt64(user &- old.user) + UInt64(system &- old.system) + UInt64(nice &- old.nice)
        let total = busy + UInt64(idle &- old.idle)
        return total == 0 ? nil : 100 * Double(busy) / Double(total)
    }
}

struct ProcessID: Hashable, Sendable {
    let pid: Int32
    let start: Int64
}

struct ProcessRow: Identifiable, Equatable, Sendable {
    let id: ProcessID
    let name: String
    let cpu: Double?
    let memory: UInt64?
    let energyWatts: Double?
    let energy1hJoules: Double?
    let energyCycleJoules: Double?
    let idleWakeupsPerSecond: Double?
    let executablePath: String?

    init(
        id: ProcessID,
        name: String,
        cpu: Double?,
        memory: UInt64?,
        energyWatts: Double? = nil,
        energy1hJoules: Double? = nil,
        energyCycleJoules: Double? = nil,
        idleWakeupsPerSecond: Double? = nil,
        executablePath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.cpu = cpu
        self.memory = memory
        self.energyWatts = energyWatts
        self.energy1hJoules = energy1hJoules
        self.energyCycleJoules = energyCycleJoules
        self.idleWakeupsPerSecond = idleWakeupsPerSecond
        self.executablePath = executablePath
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || String(id.pid).contains(query)
    }

    static func percent(current: UInt64, previous: UInt64?, elapsed: UInt64) -> Double? {
        guard let previous, current >= previous, elapsed > 0 else { return nil }
        return Double(current - previous) * 100 / Double(elapsed)
    }

    static func energyWatts(currentNanojoules: UInt64, previousNanojoules: UInt64?, elapsedSeconds: Double)
        -> Double?
    {
        guard let previousNanojoules, currentNanojoules >= previousNanojoules, elapsedSeconds > 0 else {
            return nil
        }
        return Double(currentNanojoules - previousNanojoules) / 1_000_000_000.0 / elapsedSeconds
    }

    static func rate(current: UInt64, previous: UInt64?, elapsedSeconds: Double) -> Double? {
        guard let previous, current >= previous, elapsedSeconds > 0 else { return nil }
        return Double(current - previous) / elapsedSeconds
    }
}

enum Column: String, CaseIterable {
    case name = "进程名称"
    case cpu = "CPU %"
    case memory = "内存"
    case pid = "PID"
}

enum EnergyColumn: String, CaseIterable {
    case name = "进程名称"
    case cycle = "本轮能耗"
    case energy1h = "1h能耗"
    case energy = "实时功耗"
    case wakeups = "空闲唤醒"
    case cpu = "CPU %"
    case pid = "PID"
}

struct ProcessOrder: Equatable {
    var column: Column = .cpu
    var ascending = false

    func precedes(_ lhs: ProcessRow, _ rhs: ProcessRow) -> Bool {
        func compare<T: Comparable>(_ a: T?, _ b: T?) -> Bool {
            if a == b { return lhs.id.pid < rhs.id.pid }
            guard let a else { return false }
            guard let b else { return true }
            return ascending ? a < b : a > b
        }
        switch column {
        case .cpu: return compare(lhs.cpu, rhs.cpu)
        case .memory: return compare(lhs.memory, rhs.memory)
        case .name: return compare(lhs.name, rhs.name)
        case .pid: return compare(lhs.id.pid, rhs.id.pid)
        }
    }
}

struct EnergyOrder: Equatable {
    var column: EnergyColumn = .cycle
    var ascending = false

    func precedes(_ lhs: ProcessRow, _ rhs: ProcessRow) -> Bool {
        func compare<T: Comparable>(_ a: T?, _ b: T?) -> Bool {
            if a == b { return lhs.id.pid < rhs.id.pid }
            guard let a else { return false }
            guard let b else { return true }
            return ascending ? a < b : a > b
        }
        switch column {
        case .cycle: return compare(lhs.energyCycleJoules, rhs.energyCycleJoules)
        case .energy1h: return compare(lhs.energy1hJoules, rhs.energy1hJoules)
        case .energy: return compare(lhs.energyWatts, rhs.energyWatts)
        case .wakeups: return compare(lhs.idleWakeupsPerSecond, rhs.idleWakeupsPerSecond)
        case .cpu: return compare(lhs.cpu, rhs.cpu)
        case .name: return compare(lhs.name, rhs.name)
        case .pid: return compare(lhs.id.pid, rhs.id.pid)
        }
    }
}

struct Snapshot: Sendable {
    var timestamp: Date?
    var cpu: Double?
    var memory: Capacity?
    var disk: Capacity?
    var energy: SystemEnergyReading?
    var energyWindowSeconds: TimeInterval = 0
    var energyCycleSummary: EnergyCycleSummary?
    var rows: [ProcessRow] = []
    var warnings: [String] = []
    var processError: String?

    var top: [ProcessRow] { Array(rows.prefix(5).prefix { $0.cpu != nil }) }

    var topEnergy: [ProcessRow] {
        let with1h = rows.filter { $0.energy1hJoules != nil }
        if !with1h.isEmpty {
            return Array(with1h.sorted(by: EnergyOrder(column: .energy1h).precedes).prefix(5))
        }
        let withInstant = rows.filter { $0.energyWatts != nil }
        return Array(withInstant.sorted(by: EnergyOrder(column: .energy).precedes).prefix(5))
    }

    var topEnergyCycle: [ProcessRow] {
        let withCycle = rows.filter { $0.energyCycleJoules != nil }
        if !withCycle.isEmpty {
            return Array(withCycle.sorted(by: EnergyOrder(column: .cycle).precedes).prefix(5))
        }
        return topEnergy
    }

    func filtered(query: String, order: ProcessOrder) -> [ProcessRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? rows : rows.filter { $0.matches(term) }
        return order == ProcessOrder() ? matches : matches.sorted(by: order.precedes)
    }

    func filteredEnergy(query: String, order: EnergyOrder) -> [ProcessRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? rows : rows.filter { $0.matches(term) }
        return matches.sorted(by: order.precedes)
    }
}
