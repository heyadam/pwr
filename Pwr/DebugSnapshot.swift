#if DEBUG
import AppKit
import SwiftUI

/// `Pwr --snapshot <dir>` renders the panel in light and dark to PNGs and exits.
/// Handy for checking layout without clicking the menu bar.
enum DebugSnapshot {
    /// `Pwr --test-visibility`: shows, hides and re-shows a window hosting
    /// `WindowVisibilityReader`, printing each reported state.
    @MainActor
    static func testVisibilityIfRequested() {
        guard CommandLine.arguments.contains("--test-visibility") else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 200, height: 100),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Color.clear.background(
            WindowVisibilityReader { print("visible:", $0) }))
        func spin(_ label: String) {
            print("--", label, "isVisible:", window.isVisible, "occluded-visible:",
                  window.occlusionState.contains(.visible), "key:", window.isKeyWindow)
            let end = Date().addingTimeInterval(1)
            while Date() < end {
                if let e = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                    app.sendEvent(e)
                }
            }
        }
        spin("created (not shown)")
        window.orderFrontRegardless(); window.makeKey(); spin("orderFront")
        window.orderOut(nil); spin("orderOut")
        window.orderFrontRegardless(); spin("orderFront again")
        window.close(); spin("close")
        exit(0)
    }

    /// A plausible 80-minute charge: ramps up, plateaus near the charger's limit,
    /// then tapers as the battery fills, with a short sleep gap.
    static func demoSession() -> ChargeSession {
        let start = Date().addingTimeInterval(-80 * 60)
        var session = ChargeSession(start: start, onAC: true, observedStart: true)
        for i in stride(from: 0, through: 80 * 60, by: 15) {
            let t = Double(i) / 60 // minutes
            if (38...44).contains(t) { continue } // asleep
            let ramp = min(1, t / 3)
            let taper = t < 45 ? 1 : max(0.15, exp(-(t - 45) / 18))
            let battery = 78 * ramp * taper + Double.random(in: -1.5...1.5)
            let system = 9 + 6 * sin(t / 5) + Double.random(in: -1...1) + (t > 20 && t < 30 ? 12 : 0)
            let percent = min(100, 22 + Int(t * 0.95))
            session.append(.init(date: start.addingTimeInterval(Double(i)), wattsIn: battery + system,
                                 systemLoad: system, batteryWatts: battery, percent: percent))
        }
        return session
    }

    static func demoEnergy() -> EnergyReport {
        func app(_ name: String, _ bundle: String?, _ watts: Double) -> EnergyReport.App {
            .init(id: bundle ?? "proc:" + name, name: name, bundlePath: bundle, watts: watts)
        }
        return EnergyReport(cpu: 6.8, gpu: 2.1, ane: 0.4, dram: 1.3, otherChip: 0.5, apps: [
            app("Safari", "/Applications/Safari.app", 2.4),
            app("Xcode", "/Applications/Xcode.app", 1.6),
            app("Music", "/System/Applications/Music.app", 0.42),
            app("swift-frontend", nil, 0.31),
            app("Finder", "/System/Library/CoreServices/Finder.app", 0.06),
        ], systemProcesses: 1.9)
    }

    /// Takes two real energy samples ~1.5 s apart (blocking; debug only).
    static func sampleEnergyBlocking() -> EnergyReport? {
        final class Box: @unchecked Sendable { var report: EnergyReport? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        let sampler = EnergySampler()
        Task.detached {
            _ = await sampler.sample()
            try? await Task.sleep(for: .milliseconds(1500))
            box.report = await sampler.sample()
            done.signal()
        }
        done.wait()
        return box.report
    }

    /// `Pwr --energy`: prints one real energy reading and exits.
    static func printEnergyIfRequested() {
        guard CommandLine.arguments.contains("--energy") else { return }
        guard let r = sampleEnergyBlocking() else { print("energy: unavailable"); exit(1) }
        print(String(format: "cpu %.2f  gpu %.2f  ane %.2f  dram %.2f  otherChip %.2f  (chip %.2f W)",
                     r.cpu, r.gpu, r.ane, r.dram, r.otherChip, r.chipTotal))
        for app in r.apps.prefix(8) { print(String(format: "  %6.3f W  %@", app.watts, app.name)) }
        print(String(format: "  %6.3f W  System processes", r.systemProcesses))
        exit(0)
    }

    @MainActor
    static func runIfRequested() {
        printEnergyIfRequested()
        testVisibilityIfRequested()
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        let monitor = PowerMonitor()
        if args.contains("--demo-session") { monitor.debugReplaceSession(demoSession()) }
        // Demo renders (used for the README) get made-up energy figures, so the
        // screenshots don't publish which apps are running on this Mac.
        if args.contains("--demo-session") {
            monitor.debugSetEnergy(demoEnergy())
        } else if !args.contains("--no-energy") {
            monitor.debugSetEnergy(sampleEnergyBlocking())
        }
        for scheme in [ColorScheme.light, .dark] {
            let view = PopoverView(monitor: monitor, tracksWindow: false)
                .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let cg = renderer.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            let url = dir.appendingPathComponent("panel-\(scheme == .dark ? "dark" : "light").png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print(url.path)
        }
        exit(0)
    }
}
#endif
