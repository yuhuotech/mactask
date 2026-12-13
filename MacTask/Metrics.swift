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

struct ProcessRow: Identifiable, Sendable {
    let id: ProcessID
    let name: String
    let cpu: Double?
    let memory: UInt64?

    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || String(id.pid).contains(query)
    }

    static func percent(current: UInt64, previous: UInt64?, elapsed: UInt64) -> Double? {
        guard let previous, current >= previous, elapsed > 0 else { return nil }
        return Double(current - previous) * 100 / Double(elapsed)
    }
}

enum Column: String, CaseIterable {
    case name = "进程名称"
    case cpu = "CPU %"
    case memory = "内存"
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

struct Snapshot: Sendable {
    var timestamp: Date?
    var cpu: Double?
    var memory: Capacity?
    var disk: Capacity?
    var rows: [ProcessRow] = []
    var warnings: [String] = []
    var processError: String?

    var top: [ProcessRow] { Array(rows.prefix(5).prefix { $0.cpu != nil }) }

    func filtered(query: String, order: ProcessOrder) -> [ProcessRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? rows : rows.filter { $0.matches(term) }
        return order == ProcessOrder() ? matches : matches.sorted(by: order.precedes)
    }
}
