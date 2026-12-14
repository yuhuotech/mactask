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

    @Test func linkNameParsesSockaddrDLAndRejectsInvalidBuffers() throws {
        var bytes = [UInt8](
            repeating: 0, count: MemoryLayout<if_msghdr2>.size + MemoryLayout<sockaddr_dl>.size + 8)
        let sdlOffset = MemoryLayout<if_msghdr2>.size
        var sdl = sockaddr_dl()
        sdl.sdl_family = UInt8(AF_LINK)
        sdl.sdl_nlen = 3
        withUnsafeBytes(of: &sdl) { src in
            for i in 0..<src.count { bytes[sdlOffset + i] = src[i] }
        }
        let dataOffset = sdlOffset + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
        for (i, ch) in "en0".utf8.enumerated() { bytes[dataOffset + i] = ch }

        bytes.withUnsafeBytes { raw in
            #expect(NetworkTraffic.linkName(in: raw, messageOffset: 0, messageLength: raw.count) == "en0")
            #expect(NetworkTraffic.linkName(in: raw, messageOffset: 0, messageLength: sdlOffset + 2) == nil)
        }

        // Non-AF_LINK family must be rejected.
        bytes[sdlOffset + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_family)!] = UInt8(AF_INET)
        bytes.withUnsafeBytes { raw in
            #expect(NetworkTraffic.linkName(in: raw, messageOffset: 0, messageLength: raw.count) == nil)
        }

        // Real sampling should read valid counters without throwing.
        let snapshot = try NetworkTraffic.read()
        #expect(snapshot.time > 0)
    }

    @Test func displayKeyDeduplicatesUnchangedVisualState() {
        let a = StatusReading(cpu: 12.1, speed: NetworkSpeed(upload: 1024, download: 2048))
        let b = StatusReading(cpu: 12.4, speed: NetworkSpeed(upload: 1025, download: 2049))
        let c = StatusReading(cpu: 12.6, speed: NetworkSpeed(upload: 1025, download: 2049))
        #expect(a.displayKey == b.displayKey)
        #expect(a.displayKey != c.displayKey)
        #expect(a.accessibilityLabel.contains("12"))
    }

    @MainActor @Test func imageIsDynamicAndFixedWidth() throws {
        let reading = StatusReading(cpu: 7, speed: NetworkSpeed(upload: 11674, download: 68200))
        let first = reading.menuImage()
        #expect(first.isTemplate)
        #expect(first.size == StatusReading.menuImageSize)
        let full = StatusReading(cpu: 100, speed: NetworkSpeed(upload: 0, download: 0)).menuImage()
        #expect(full.size == first.size)
        let firstData = try #require(first.tiffRepresentation)
        let fullData = try #require(full.tiffRepresentation)
        #expect(firstData != fullData)
    }

    @MainActor private func waitUntil(
        timeout: Duration = .seconds(3), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor @Test func statusRunsWithNoVisibleWindowsAndResetsAfterSleep() async throws {
        let monitor = Monitor()
        defer { monitor.setSleeping(true) }
        try await waitUntil { monitor.status.cpu != nil && monitor.status.speed != nil }
        #expect(monitor.snapshot.timestamp == nil)
        #expect(monitor.status.cpu != nil)
        #expect(monitor.status.networkError == nil)
        let rate = try #require(monitor.status.speed)
        #expect(rate.upload >= 0 && rate.download >= 0)
        monitor.setSleeping(true)
        #expect(monitor.status.cpu == nil)
        #expect(monitor.status.speed == nil)
        monitor.setSleeping(false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(monitor.status.speed == nil)
        try await waitUntil { monitor.status.speed != nil }
        #expect(monitor.status.speed != nil)
        #expect(monitor.snapshot.timestamp == nil)
    }

    @MainActor @Test func menuPopoverPanelSupportsFullscreenSpacesAndClampsFrame() {
        let panel = MenuPopoverPanel()
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.level == .popUpMenu)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Normal centered positioning below menu bar.
        let centered = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 900, y: 876, width: 68, height: 24),
            screenFrame: screen
        )
        #expect(centered.origin.x == 764)
        #expect(centered.maxY == 870)

        // Right-edge clamping when status icon is near top-right corner of screen.
        let clampedRight = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 1360, y: 876, width: 68, height: 24),
            screenFrame: screen
        )
        #expect(clampedRight.maxX == 1432)
        #expect(clampedRight.maxY == 870)

        // Left-edge clamping on narrow/secondary screen.
        let clampedLeft = StatusBarPanelLayout.frame(
            for: NSSize(width: 340, height: 320),
            anchor: NSRect(x: 10, y: 876, width: 68, height: 24),
            screenFrame: screen
        )
        #expect(clampedLeft.minX == 8)
    }
}
