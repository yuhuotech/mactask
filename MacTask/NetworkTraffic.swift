import Darwin
import Foundation

struct NetworkSpeed: Equatable, Sendable {
    let upload: Double
    let download: Double

    static func format(_ bytes: Double) -> String {
        let units = ["B/s", "K/s", "M/s", "G/s", "T/s"]
        var value = bytes
        var unit = 0
        while value.rounded() >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let digits = unit == 0 || value >= 100 ? 0 : 1
        return String(format: "%.*f %@", digits, value, units[unit])
    }
}

struct NetworkTraffic: Sendable {
    struct Counter: Sendable {
        let sent: UInt64
        let received: UInt64
    }

    let time: TimeInterval
    let interfaces: [UInt16: Counter]

    func speed(since old: NetworkTraffic) -> NetworkSpeed? {
        let elapsed = time - old.time
        guard elapsed > 0 else { return nil }
        var upload = 0.0
        var download = 0.0
        for (index, current) in interfaces {
            // 只比较同一网卡的连续读数，避免切换网络或计数器重置时产生尖峰。
            guard let previous = old.interfaces[index],
                current.sent >= previous.sent, current.received >= previous.received
            else { continue }
            upload += Double(current.sent - previous.sent)
            download += Double(current.received - previous.received)
        }
        return NetworkSpeed(upload: upload / elapsed, download: download / elapsed)
    }

    static func read() throws -> NetworkTraffic {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var buffer = [UInt8](repeating: 0, count: size + 1024)
        size = buffer.count
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var counters = [UInt16: Counter]()
        try buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset < size {
                guard size - offset >= 4 else { throw CocoaError(.fileReadCorruptFile) }
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { throw CocoaError(.fileReadCorruptFile) }
                defer { offset += length }
                guard raw[offset + 3] == RTM_IFINFO2 else { continue }
                guard length >= MemoryLayout<if_msghdr2>.size else { throw CocoaError(.fileReadCorruptFile) }
                let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let active = IFF_UP | IFF_RUNNING
                guard info.ifm_flags & active == active else { continue }
                let data = info.ifm_data
                // Wi-Fi 和有线网络都使用 en 接口，避免叠加 utun、回环和点对点接口的流量。
                if data.ifi_type != IFT_CELLULAR {
                    guard data.ifi_type == IFT_ETHER else { continue }
                    var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                    guard let interface = if_indextoname(UInt32(info.ifm_index), &name),
                        String(cString: interface).hasPrefix("en")
                    else { continue }
                }
                counters[info.ifm_index] = Counter(sent: data.ifi_obytes, received: data.ifi_ibytes)
            }
        }
        return NetworkTraffic(time: ProcessInfo.processInfo.systemUptime, interfaces: counters)
    }
}
