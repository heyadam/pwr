import Foundation

/// One continuous stretch on the same power source: from plug-in to unplug
/// (a charge session), or from unplug to plug-in (a battery session).
/// Persisted so that relaunching the app mid-charge keeps the graph.
struct ChargeSession: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable {
        var date: Date
        /// Watts from the charger (nil on battery or if telemetry is missing).
        var wattsIn: Double?
        /// Watts the Mac is consuming.
        var systemLoad: Double?
        /// Watts into (+) or out of (−) the battery.
        var batteryWatts: Double?
        var percent: Int?
        /// True when there was no data between the previous sample and this one
        /// (sleep, app not running, a brief unplug). Decided once, at append time,
        /// so later thinning can't turn sparse-but-continuous data into fake gaps.
        var gapBefore = false
    }

    let start: Date
    let onAC: Bool
    /// False when the session began at app launch rather than at a plug event,
    /// so its true start time is unknown.
    let observedStart: Bool
    private(set) var samples: [Sample] = []

    static let minSpacing: TimeInterval = 5
    /// Samples further apart than this (at append time) mark a gap.
    static let gapThreshold: TimeInterval = 90
    private static let maxSamples = 4000

    var end: Date { samples.last?.date ?? start }
    var duration: TimeInterval { end.timeIntervalSince(start) }

    /// Adds a sample. One that lands within `minSpacing` of the previous sample
    /// replaces it instead, so quick re-reads (e.g. right after plugging in, when
    /// adapter data is still settling) refine the latest point rather than being lost.
    mutating func append(_ sample: Sample) {
        var sample = sample
        if let last = samples.last {
            let dt = sample.date.timeIntervalSince(last.date)
            if dt < Self.minSpacing - 0.5 {
                sample.gapBefore = last.gapBefore || pendingGap
                pendingGap = false
                samples[samples.count - 1] = sample
                return
            }
            sample.gapBefore = sample.gapBefore || pendingGap || dt > Self.gapThreshold
        }
        pendingGap = false
        samples.append(sample)
        if samples.count > Self.maxSamples { thinOldestHalf() }
    }

    /// Marks that the next sample follows a period with no data.
    mutating func markGap() {
        pendingGap = true
    }

    /// Long sessions: roughly halve the sample count by re-binning each segment
    /// into time bins twice the current average spacing. Resolution stays even
    /// across the whole session (the plug-in ramp keeps as much detail as the
    /// rest), and each segment's first and last samples are kept exactly, so
    /// session and gap boundaries and energy totals don't drift.
    private mutating func thinOldestHalf() {
        guard let first = samples.first, let last = samples.last, samples.count > 2 else { return }
        let width = max(Self.minSpacing, 2 * last.date.timeIntervalSince(first.date) / Double(samples.count))

        // Split at gaps.
        var segments: [[Sample]] = []
        for s in samples {
            if s.gapBefore || segments.isEmpty { segments.append([s]) } else { segments[segments.count - 1].append(s) }
        }

        var thinned: [Sample] = []
        thinned.reserveCapacity(samples.count / 2 + segments.count * 2)
        for segment in segments {
            guard segment.count > 2 else { thinned += segment; continue }
            let head = segment[0], tail = segment[segment.count - 1]
            thinned.append(head)
            var bin: [Sample] = []
            var binIndex = 0
            for s in segment[1..<(segment.count - 1)] {
                let index = Int(s.date.timeIntervalSince(head.date) / width)
                if index != binIndex, !bin.isEmpty { thinned.append(Self.average(bin)); bin = [] }
                binIndex = index
                bin.append(s)
            }
            if !bin.isEmpty { thinned.append(Self.average(bin)) }
            thinned.append(tail)
        }
        samples = thinned
    }

    private static func average(_ group: [Sample]) -> Sample {
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        let t0 = group[0].date
        return Sample(date: t0 + group.map { $0.date.timeIntervalSince(t0) }.reduce(0, +) / Double(group.count),
                      wattsIn: mean(group.compactMap(\.wattsIn)),
                      systemLoad: mean(group.compactMap(\.systemLoad)),
                      batteryWatts: mean(group.compactMap(\.batteryWatts)),
                      percent: group.last?.percent,
                      gapBefore: false)
    }

    // A gap requested by markGap() applies to the next appended sample.
    private var pendingGap = false

    private enum CodingKeys: String, CodingKey { case start, onAC, observedStart, samples }
}

// MARK: - Summary (computed once per published update)

extension ChargeSession {
    /// The value the chart is primarily about: watts in from the charger while
    /// plugged in, the Mac's consumption on battery.
    func primary(_ s: Sample) -> Double? { onAC ? s.wattsIn : s.systemLoad ?? s.batteryWatts.map(abs) }

    struct ChartPoint: Identifiable, Equatable, Sendable {
        let date: Date
        let primary: Double
        let battery: Double?
        let percent: Int?
        /// Contiguous run index; a new segment starts after a gap.
        let segment: Int
        var id: Date { date }
    }

    /// Everything the chart needs, derived in one pass so the view doesn't
    /// re-walk thousands of samples on every render.
    struct Summary: Equatable, Sendable {
        let start: Date
        let end: Date
        let onAC: Bool
        let observedStart: Bool
        let points: [ChartPoint]
        /// Raw (un-averaged) peak, so a short spike still counts.
        let peak: Double?
        let average: Double?
        let energyWh: Double?
        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    func summary(targetPoints: Int = 160) -> Summary {
        var peak: Double?
        var wh = 0.0, hours = 0.0, anyEnergy = false
        var previous: (date: Date, value: Double)?

        // Segments of contiguous, usable samples.
        var segments: [[Sample]] = []
        for s in samples {
            guard let v = primary(s) else { previous = nil; continue }
            peak = max(peak ?? v, v)
            if let p = previous, !s.gapBefore {
                let dt = s.date.timeIntervalSince(p.date)
                wh += (p.value + v) / 2 * dt / 3600
                hours += dt / 3600
                anyEnergy = true
                segments[segments.count - 1].append(s)
            } else {
                segments.append([s])
            }
            previous = (s.date, v)
        }

        let bucket = max(duration / Double(targetPoints), Self.minSpacing)
        var points: [ChartPoint] = []
        for (index, segment) in segments.enumerated() {
            var group: [Sample] = []
            func flush() {
                guard !group.isEmpty else { return }
                let values = group.compactMap(primary)
                let batteries = group.compactMap(\.batteryWatts)
                points.append(ChartPoint(
                    date: group[group.count / 2].date,
                    primary: values.reduce(0, +) / Double(values.count),
                    battery: batteries.isEmpty ? nil : batteries.reduce(0, +) / Double(batteries.count),
                    percent: group.last?.percent, segment: index))
                group = []
            }
            for s in segment {
                if let first = group.first, s.date.timeIntervalSince(first.date) >= bucket { flush() }
                group.append(s)
            }
            flush()
        }

        let energy = anyEnergy ? wh : nil
        let average = energy.flatMap { hours > 0 ? $0 / hours : nil } ?? peak
        return Summary(start: start, end: end, onAC: onAC, observedStart: observedStart,
                       points: points, peak: peak, average: average, energyWh: energy)
    }
}

// MARK: - Axis

enum ChartScale {
    struct YScale: Equatable {
        let lower: Double
        let upper: Double
        let ticks: [Double]
    }

    /// A "nice" y-range for the given values.
    /// - The floor is 0 when the data's low point is near zero; otherwise it's
    ///   raised to just below the data so ramps and tapers fill the height.
    /// - Gridlines sit on round steps (e.g. 0 / 50 / 100 W), but the top edge
    ///   stops at a finer round number just above the peak (110 W, not 150 W).
    static func y(for values: [Double], including reference: Double? = nil, minimumSpan: Double = 4) -> YScale {
        guard var lo = values.min(), var hi = values.max() else {
            return YScale(lower: 0, upper: 10, ticks: [0, 5, 10])
        }
        if let reference { hi = max(hi, reference); lo = min(lo, reference) }
        // Nearly flat data: widen symmetrically so noise isn't magnified into drama.
        if hi - lo < minimumSpan {
            let pad = (minimumSpan - (hi - lo)) / 2
            lo = max(0, lo - pad); hi = lo + minimumSpan
        }
        let span = hi - lo
        // A low point within ~40% of the high (or under 3 W) is close enough to 0 to just use 0.
        let zeroBased = lo <= max(hi * 0.4, 3)
        let floorTarget = zeroBased ? 0 : lo - span * 0.2
        // Headroom so the peak doesn't touch the top; a bit more when the
        // reference line is drawn, to leave room for its label above it.
        let ceilingTarget = hi + span * (reference == nil ? 0.08 : 0.16)

        let step = niceStep((ceilingTarget - floorTarget) / 3)
        let fine = step / 5
        let lower = max(0, (floorTarget / fine).rounded(.down) * fine)
        let upper = max((ceilingTarget / fine).rounded(.up) * fine, lower + fine)
        let firstTick = (lower / step).rounded(.up) * step
        let ticks = stride(from: firstTick, through: upper + 1e-9, by: step).map { $0 }
        return YScale(lower: lower, upper: upper, ticks: ticks)
    }

    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(raw)))
        let n = raw / magnitude
        let nice: Double = n <= 1 ? 1 : n <= 2 ? 2 : n <= 2.5 ? 2.5 : n <= 5 ? 5 : 10
        return nice * magnitude
    }
}

// MARK: - Persistence

extension ChargeSession {
    /// Resolved once; creating the directory every save was wasted work.
    private static let fileURL: URL? = {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Pwr", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("session.json")
    }()

    static func loadSaved() -> ChargeSession? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ChargeSession.self, from: data)
    }

    /// Synchronous save, for quit and sleep where the process may stop right after.
    func save() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Encodes and writes off the main actor.
    func saveInBackground() {
        let copy = self
        Task.detached(priority: .utility) { copy.save() }
    }

    /// Resume a saved session only if it's on the same power source and recent
    /// enough that the source can't have changed in between.
    func canResume(onAC: Bool, now: Date = .now) -> Bool {
        self.onAC == onAC && now.timeIntervalSince(end) < 15 * 60
    }
}
