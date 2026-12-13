import AppKit
import Testing

@testable import MacTask

struct StatusTests {
    @Test func ringAndSpeedLabels() {
        #expect(StatusReading().cpuText == "–")
        #expect(StatusReading(cpu: 0).cpuText == "00")
        #expect(StatusReading(cpu: 6.7).cpuText == "07")
        #expect(StatusReading(cpu: 37.2).cpuText == "37")
        #expect(StatusReading(cpu: 100).cpuText == "100")
        #expect(NetworkSpeed.format(0) == "0 B/s")
        #expect(NetworkSpeed.format(1023) == "1023 B/s")
        #expect(NetworkSpeed.format(1024) == "1.0 K/s")
        #expect(NetworkSpeed.format(11674) == "11.4 K/s")
        #expect(NetworkSpeed.format(1_572_864) == "1.5 M/s")
        #expect(NetworkSpeed.format(1_073_741_824) == "1.0 G/s")
    }

    @Test func trafficUsesMatchingInterfacesAndActualElapsedTime() {
        let initial = NetworkTraffic(
            time: 4,
            interfaces: [
                1: .init(sent: 10, received: 20),
                2: .init(sent: 50, received: 30),
                3: .init(sent: 1000, received: 1000),
                4: .init(sent: 2000, received: 3000),
            ])
        let next = NetworkTraffic(
            time: 6.5,
            interfaces: [
                1: .init(sent: 110, received: 220),
                2: .init(sent: 100, received: 80),
                3: .init(sent: 0, received: 0),
                5: .init(sent: 1_000_000, received: 2_000_000),
            ])
        #expect(next.speed(since: initial) == NetworkSpeed(upload: 60, download: 100))
        #expect(initial.speed(since: initial) == nil)
        #expect(initial.speed(since: next) == nil)
        let offline = NetworkTraffic(time: 9, interfaces: [:])
        #expect(offline.speed(since: next) == NetworkSpeed(upload: 0, download: 0))
    }

    @MainActor @Test func imageIsDynamicAndFixedWidth() throws {
        let reading = StatusReading(cpu: 7, speed: NetworkSpeed(upload: 11674, download: 68200))
        let first = reading.menuImage()
        #expect(first.isTemplate)
        #expect(first.size == NSSize(width: 87, height: 22))
        let full = StatusReading(cpu: 100, speed: NetworkSpeed(upload: 0, download: 0)).menuImage()
        #expect(full.size == first.size)
        let firstData = try #require(first.tiffRepresentation)
        let fullData = try #require(full.tiffRepresentation)
        #expect(firstData != fullData)
    }

    @MainActor @Test func statusRunsWithNoVisibleWindowsAndResetsAfterSleep() async throws {
        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(monitor.snapshot.timestamp == nil)
        #expect(monitor.status.cpu != nil)
        #expect(monitor.status.networkError == nil)
        let rate = try #require(monitor.status.speed)
        #expect(rate.upload >= 0 && rate.download >= 0)
        monitor.setSleeping(true)
        #expect(monitor.status.cpu == nil)
        #expect(monitor.status.speed == nil)
        monitor.setSleeping(false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(monitor.status.speed == nil)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(monitor.status.speed != nil)
        #expect(monitor.snapshot.timestamp == nil)
    }
}
