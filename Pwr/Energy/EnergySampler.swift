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
    /// Reports are averaged over this many seconds so the figures don't bounce.
    static let window: TimeInterval = 10

    private let ioReport = IOReportEnergy()
    /// Recent per-interval reports, oldest first, with each interval's length.
    private var recent: [(end: ContinuousClock.Instant, seconds: Double, report: EnergyReport)] = []
    private var previousEnergy: [pid_t: UInt64] = [:]
    private var previousTime: ContinuousClock.Instant?
    /// pid → (group key, display name, bundle path). Cleared for pids that exit.
    private var identityCache: [pid_t: (key: String, name: String, bundle: String?)] = [:]

    var isAvailable: Bool { ioReport != nil }

    /// Drop baselines so the next `sample()` measures a fresh interval.
    func reset() {
        ioReport?.reset()
        previousEnergy = [:]
        previousTime = nil
        recent = []
    }

    /// Time-weighted average power over the last `window` seconds of samples.
    /// Nil on the first call after `reset()`.
    func sample() -> EnergyReport? {
        let now = ContinuousClock.now
        guard let interval = sampleInterval(now: now) else { return nil }
        recent.append((now, interval.seconds, interval.report))
        recent.removeAll { now.seconds(since: $0.end) >= Self.window }
        return Self.average(recent.map { ($0.seconds, $0.report) })
    }

    /// Weights each interval by its length. An app missing from an interval used
    /// nothing in it (idle or exited), so it counts as zero there.
    static func average(_ intervals: [(seconds: Double, report: EnergyReport)]) -> EnergyReport? {
        let total = intervals.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return nil }
        func avg(_ value: (EnergyReport) -> Double) -> Double {
            intervals.reduce(0) { $0 + value($1.report) * $1.seconds } / total
        }
        var apps: [String: (app: EnergyReport.App, joules: Double)] = [:]
        for (seconds, report) in intervals {
            for app in report.apps {
                apps[app.id, default: (app, 0)].joules += app.watts * seconds
                apps[app.id]?.app = app // latest name and path
            }
        }
        let averagedApps = apps.values
            .map { EnergyReport.App(id: $0.app.id, name: $0.app.name, bundlePath: $0.app.bundlePath,
                                    watts: $0.joules / total) }
            .sorted { $0.watts > $1.watts }
        return EnergyReport(cpu: avg(\.cpu), gpu: avg(\.gpu), ane: avg(\.ane), dram: avg(\.dram),
                            otherChip: avg(\.otherChip), apps: averagedApps,
                            systemProcesses: avg(\.systemProcesses))
    }

    /// Power over the interval since the previous call.
    private func sampleInterval(now: ContinuousClock.Instant) -> (seconds: Double, report: EnergyReport)? {
        let chip = ioReport?.read()

        var energy: [pid_t: UInt64] = [:]
        for pid in Self.allPIDs() {
            if let e = Self.energyNanojoules(pid) { energy[pid] = e }
        }
        defer {
            previousEnergy = energy
            previousTime = now
            identityCache = identityCache.filter { energy[$0.key] != nil }
        }
        guard let previousTime, let chip else { return nil }
        let seconds = now.seconds(since: previousTime)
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

        let report = EnergyReport(cpu: chip.cpu, gpu: chip.gpu, ane: chip.ane, dram: chip.dram,
                                  otherChip: chip.otherChip, apps: apps,
                                  systemProcesses: max(0, chip.cpu - attributed))
        return (seconds, report)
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
