import SwiftUI

@main
struct PwrApp: App {
    @State private var monitor = PowerMonitor()

    init() {
        #if DEBUG
        DebugSnapshot.runIfRequested()
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(monitor: monitor)
        } label: {
            MenuBarLabel(snapshot: monitor.snapshot)
        }
        .menuBarExtraStyle(.window)
    }
}
