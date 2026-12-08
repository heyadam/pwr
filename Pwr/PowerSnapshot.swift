import Foundation
import IOKit

/// A point-in-time reading of the battery and power adapter, read from the
/// `AppleSmartBattery` IORegistry entry. Every field is optional because keys
/// vary across hardware (and desktops have no battery at all).
struct PowerSnapshot: Equatable, Sendable {
    // Battery
    var hasBattery = false
    var percent: Int?
    var isCharging = false
    var isPluggedIn = false
    var isFullyCharged = false
    var minutesToFull: Int?
    var minutesToEmpty: Int?

    /// Battery voltage in volts and current in amps (+ charging / − discharging).
    var batteryVolts: Double?
    var batteryAmps: Double?

    var cycleCount: Int?
    var currentCapacity_mAh: Int?
    var fullChargeCapacity_mAh: Int?
    /// Learned full-charge capacity; what System Settings' "Maximum Capacity" tracks.
    var nominalCapacity_mAh: Int?
    var designCapacity_mAh: Int?
    var temperatureC: Double?

    // Adapter
    var adapterWatts: Int?
    var adapterVolts: Double?
    var adapterAmps: Double?
    var adapterIsWireless = false

    // Live telemetry
    var wattsIn: Double?
    var systemLoadWatts: Double?

    /// Watts flowing into (+) or out of (−) the battery.
    var batteryWatts: Double? {
        guard let v = batteryVolts, let a = batteryAmps else { return nil }
        return v * a
    }

    /// Nominal (learned) capacity relative to design capacity. Not clamped:
    /// a new battery can legitimately read slightly above 100%.
    var healthPercent: Int? {
        guard let full = nominalCapacity_mAh ?? fullChargeCapacity_mAh,
              let design = designCapacity_mAh, design > 0 else { return nil }
        return Int((Double(full) / Double(design) * 100).rounded())
    }

    enum ChargeState: Equatable, Sendable {
        /// No battery (desktop Mac): running purely on external power.
        case externalOnly
        case charging
        case full
        /// Plugged in, battery idle: Optimized Charging, a charge limit, etc.
        case paused
        /// Plugged in, but the charger can't keep up and the battery is draining.
        case drainingOnAC
        case onBattery
    }

    var state: ChargeState {
        guard hasBattery else { return .externalOnly }
        if isCharging { return .charging }
        guard isPluggedIn else { return .onBattery }
        if let w = batteryWatts, w < -0.5 { return .drainingOnAC }
        if isFullyCharged || (percent ?? 0) >= 100 { return .full }
        return .paused
    }

    /// A Mac with no battery service: assume it's on external power.
    static let noBattery = PowerSnapshot(hasBattery: false, isPluggedIn: true)
}

// MARK: - Reading

extension PowerSnapshot {
    /// Returns nil if the registry read failed transiently (callers should keep
    /// the previous value), `.noBattery` if there is no battery at all.
    static func read() -> PowerSnapshot? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return .noBattery }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanaged?.takeRetainedValue() as? [String: Any]
        else { return nil }

        return PowerSnapshot(props)
    }

    init(_ p: [String: Any]) {
        let battery = p["BatteryData"] as? [String: Any] ?? [:]
        let adapter = p["AdapterDetails"] as? [String: Any] ?? [:]
        let telemetry = p["PowerTelemetryData"] as? [String: Any] ?? [:]

        hasBattery = (p["BatteryInstalled"] as? Bool) ?? (p["CurrentCapacity"] != nil)
        isPluggedIn = (p["ExternalConnected"] as? Bool) ?? !hasBattery
        isCharging = (p["IsCharging"] as? Bool) ?? false
        isFullyCharged = (p["FullyCharged"] as? Bool) ?? false

        if let cur = Self.int(p["CurrentCapacity"]), let max = Self.int(p["MaxCapacity"]), max > 0 {
            // On Apple silicon MaxCapacity is 100 and CurrentCapacity is already a percentage.
            percent = max == 100 ? cur : Int((Double(cur) / Double(max) * 100).rounded())
        }

        minutesToFull = Self.minutes(p["AvgTimeToFull"])
        minutesToEmpty = Self.minutes(p["AvgTimeToEmpty"])

        if let mv = Self.int(p["Voltage"]) { batteryVolts = Double(mv) / 1000 }
        if let ma = Self.signed(p["InstantAmperage"] ?? p["Amperage"]) { batteryAmps = Double(ma) / 1000 }

        cycleCount = Self.int(p["CycleCount"])
        currentCapacity_mAh = Self.int(battery["AppleRawCurrentCapacity"] ?? p["AppleRawCurrentCapacity"])
        fullChargeCapacity_mAh = Self.int(battery["AppleRawMaxCapacity"] ?? p["AppleRawMaxCapacity"])
        designCapacity_mAh = Self.int(battery["DesignCapacity"] ?? p["DesignCapacity"])
        nominalCapacity_mAh = Self.int(battery["NominalChargeCapacity"] ?? p["NominalChargeCapacity"])
        if let t = Self.int(p["Temperature"] ?? battery["Temperature"] ?? p["VirtualTemperature"]), t > 0 {
            temperatureC = Double(t) / 100
        }

        if isPluggedIn {
            adapterWatts = Self.int(adapter["Watts"]).flatMap { $0 > 0 ? $0 : nil }
            if let mv = Self.int(adapter["AdapterVoltage"]), mv > 0 { adapterVolts = Double(mv) / 1000 }
            if let ma = Self.int(adapter["Current"]), ma > 0 { adapterAmps = Double(ma) / 1000 }
            adapterIsWireless = (adapter["IsWireless"] as? Bool) ?? false

            if let mw = Self.int(telemetry["SystemPowerIn"]), mw > 0 {
                wattsIn = Double(mw) / 1000
            } else if let mv = Self.int(telemetry["SystemVoltageIn"]), let ma = Self.int(telemetry["SystemCurrentIn"]) {
                wattsIn = Double(mv) * Double(ma) / 1_000_000
            }
        }

        if let mw = Self.int(telemetry["SystemLoad"]), mw > 0 {
            systemLoadWatts = Double(mw) / 1000
        } else if let bw = batteryWatts, !isPluggedIn {
            systemLoadWatts = abs(bw)
        }
    }

    // MARK: Helpers

    private static func int(_ v: Any?) -> Int? {
        switch v {
        case let n as NSNumber: n.intValue
        case let i as Int: i
        default: nil
        }
    }

    /// IOKit hands back signed currents as large unsigned values; reinterpret the bits.
    private static func signed(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber else { return nil }
        return Int(Int64(bitPattern: n.uint64Value))
    }

    /// 65535 means "still calculating".
    private static func minutes(_ v: Any?) -> Int? {
        guard let m = int(v), m > 0, m < 65535 else { return nil }
        return m
    }
}

// MARK: - Smoothing

extension ContinuousClock.Instant {
    /// Seconds elapsed since `earlier`. The continuous clock keeps counting through
    /// sleep and ignores wall-clock changes, so rolling windows can't go stale.
    func seconds(since earlier: Self) -> Double {
        let d = earlier.duration(to: self).components
        return Double(d.seconds) + Double(d.attoseconds) * 1e-18
    }
}

/// Rolling average of the live power figures (watts in, system load, battery
/// current) over the last `window` seconds, so the panel and menu bar don't
/// jump on every poll. Everything else passes through as read.
///
/// The window restarts whenever the Mac is plugged in, unplugged, or starts or
/// stops charging, so the averaged watts never disagree with the status line.
/// Readings are time-weighted: the extra readings taken right after a plug
/// event count only for the short time they cover.
struct PowerSmoother {
    static let window: Double = 10

    private struct Reading {
        let time: ContinuousClock.Instant
        let wattsIn: Double?
        let systemLoad: Double?
        let batteryAmps: Double?
    }

    private var readings: [Reading] = []
    /// When the newest reading dropped from the window was taken, so the oldest
    /// kept reading is weighted by the time it actually covers.
    private var droppedBefore: ContinuousClock.Instant?
    private var state: (pluggedIn: Bool, charging: Bool)?

    mutating func smooth(_ s: PowerSnapshot, at now: ContinuousClock.Instant = .now) -> PowerSnapshot {
        if state?.pluggedIn != s.isPluggedIn || state?.charging != s.isCharging {
            readings.removeAll()
            droppedBefore = nil
            state = (s.isPluggedIn, s.isCharging)
        }
        while let first = readings.first, now.seconds(since: first.time) >= Self.window {
            droppedBefore = first.time
            readings.removeFirst()
        }
        readings.append(Reading(time: now, wattsIn: s.wattsIn, systemLoad: s.systemLoadWatts,
                                batteryAmps: s.batteryAmps))

        // A field missing from the latest reading stays missing (row hidden).
        var out = s
        let weights = self.weights(now: now)
        if s.wattsIn != nil { out.wattsIn = mean(\.wattsIn, weights) }
        if s.systemLoadWatts != nil { out.systemLoadWatts = mean(\.systemLoad, weights) }
        if s.batteryAmps != nil { out.batteryAmps = mean(\.batteryAmps, weights) }
        return out
    }

    /// Each reading stands for the time since the one before it, clipped to the
    /// window. With no earlier reading (just after a restart), the first one is
    /// assumed to cover as long as the gap to the second.
    private func weights(now: ContinuousClock.Instant) -> [Double] {
        let windowStart = now.advanced(by: .seconds(-Self.window))
        return readings.indices.map { i in
            let start: ContinuousClock.Instant
            if i > 0 {
                start = readings[i - 1].time
            } else if let droppedBefore {
                start = max(droppedBefore, windowStart)
            } else if readings.count > 1 {
                start = readings[0].time.advanced(by: readings[0].time.duration(to: readings[1].time) * -1)
            } else {
                return 1
            }
            return max(readings[i].time.seconds(since: start), 0.001)
        }
    }

    private func mean(_ field: KeyPath<Reading, Double?>, _ weights: [Double]) -> Double? {
        var sum = 0.0, total = 0.0
        for (reading, weight) in zip(readings, weights) {
            guard let value = reading[keyPath: field] else { continue }
            sum += value * weight
            total += weight
        }
        return total > 0 ? sum / total : nil
    }
}
