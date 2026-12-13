import SwiftUI

@main
struct MacTaskApp: App {
    @State private var monitor = Monitor()

    var body: some Scene {
        Window("MacTask", id: "main") {
            Dashboard(monitor: monitor)
                .background(WindowObserver(surface: .main, monitor: monitor))
        }
        .defaultSize(width: 900, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuPanel(monitor: monitor)
                .background(WindowObserver(surface: .panel, monitor: monitor))
        } label: {
            Image(nsImage: monitor.status.menuImage())
                .accessibilityLabel(
                    "MacTask，CPU \(monitor.status.cpuText)，上行 \(monitor.status.upload)，下行 \(monitor.status.download)"
                )
        }
        .menuBarExtraStyle(.window)
    }
}
