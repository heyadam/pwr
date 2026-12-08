import Darwin
import Foundation

/// Where the power is going right now: per-component watts from IOReport, and
/// per-app processor watts from each process's cumulative energy counter
/// (`ri_energy_nj`). Only sampled while the panel is open.
struct EnergyReport: Equatable, Sendable {
    struct App: Identifiable, Equatable, Sendable {
        /// The outermost `.app` bundle path, or the process name for command-line tools.
        let id: String
        let name: String
        let bundlePath: String?
        let watts: Double
    }

    var cpu: Double
    var gpu: Double
    var ane: Double
    var dram: Double
    var otherChip: Double
    /// Highest first. Helpers are grouped under their app.
    var apps: [App]
    /// Processor energy from processes this user can't read (root-owned: WindowServer,
    /// kernel_task, system daemons): the CPU total minus everything attributed to apps.
    var systemProcesses: Double

    var chipTotal: Double { cpu + gpu + ane + dram + otherChip }
}

actor EnergySampler {
    private let ioReport = IOReportEnergy()
    private var previousEnergy: [pid_t: UInt64] = [:]
    private var previousDate: Date?
    /// pid → (group key, display name, bundle path). Cleared for pids that exit.
    private var identityCache: [pid_t: (key: String, name: String, bundle: String?)] = [:]

    var isAvailable: Bool { ioReport != nil }

    /// Drop baselines so the next `sample()` measures a fresh interval.
    func reset() {
        ioReport?.reset()
        previousEnergy = [:]
        previousDate = nil
    }

    /// Average power since the previous call. Nil on the first call after `reset()`.
    func sample() -> EnergyReport? {
        let now = Date()
        let chip = ioReport?.read()

        var energy: [pid_t: UInt64] = [:]
        for pid in Self.allPIDs() {
            if let e = Self.energyNanojoules(pid) { energy[pid] = e }
        }
        defer {
            previousEnergy = energy
            previousDate = now
            identityCache = identityCache.filter { energy[$0.key] != nil }
        }
        guard let previousDate, let chip else { return nil }
        let seconds = now.timeIntervalSince(previousDate)
        guard seconds > 0.2 else { return nil }

        var byApp: [String: (name: String, bundle: String?, watts: Double)] = [:]
        for (pid, e1) in energy {
            guard let e0 = previousEnergy[pid], e1 > e0 else { continue }
            let watts = Double(e1 - e0) / 1e9 / seconds
            let id = identity(of: pid)
            byApp[id.key, default: (id.name, id.bundle, 0)].watts += watts
        }

        let apps = byApp.map { EnergyReport.App(id: $0.key, name: $0.value.name, bundlePath: $0.value.bundle, watts: $0.value.watts) }
            .sorted { $0.watts > $1.watts }
        let attributed = apps.reduce(0) { $0 + $1.watts }

        return EnergyReport(cpu: chip.cpu, gpu: chip.gpu, ane: chip.ane, dram: chip.dram,
                            otherChip: chip.otherChip, apps: apps,
                            systemProcesses: max(0, chip.cpu - attributed))
    }

    // MARK: - Processes

    private static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(got, 0))))
    }

    /// Cumulative energy in nanojoules. Fails (nil) for other users' processes.
    private static func energyNanojoules(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? info.ri_energy_nj : nil
    }

    /// C string in a fixed buffer → String, stopping at the first NUL.
    private static func string(_ buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Groups helpers under the app that owns them: the outermost `.app` in the
    /// executable's path ("Antigravity Helper (Renderer)" → "Antigravity").
    private func identity(of pid: pid_t) -> (key: String, name: String, bundle: String?) {
        if let cached = identityCache[pid] { return cached }
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = pathLength > 0 ? Self.string(pathBuffer) : ""

        let result: (key: String, name: String, bundle: String?)
        if let range = path.range(of: ".app/") {
            let bundle = String(path[..<range.lowerBound]) + ".app"
            let name = FileManager.default.displayName(atPath: bundle)
            result = (bundle, name.hasSuffix(".app") ? String(name.dropLast(4)) : name, bundle)
        } else {
            var nameBuffer = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            let name = Self.string(nameBuffer)
            let display = name.isEmpty ? (path as NSString).lastPathComponent : name
            result = ("proc:" + display, display.isEmpty ? "pid \(pid)" : display, nil)
        }
        identityCache[pid] = result
        return result
    }
}
