import Foundation

/// Minimal binding to the private IOReport library (the same source tools like
/// `macmon` use), loaded with `dlopen` so there is no link-time dependency.
/// Subscribes to the "Energy Model" group, which reports cumulative energy per
/// SoC component (CPU, GPU, ANE, DRAM, …) without root.
///
/// Not thread-safe; owned by `EnergySampler` (an actor).
final class IOReportEnergy {
    private typealias CopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias CreateSubscription = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    private typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateSamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias ChannelString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias SimpleIntegerValue = @convention(c) (CFDictionary, Int32) -> Int64

    private let createSamples: CreateSamples
    private let createDelta: CreateSamplesDelta
    private let channelName: ChannelString
    private let unitLabel: ChannelString
    private let integerValue: SimpleIntegerValue

    private let subscription: OpaquePointer
    private let subscribedChannels: CFMutableDictionary
    private var previous: (sample: CFDictionary, time: ContinuousClock.Instant)?

    /// Joules per second per SoC component since the previous call.
    struct Reading {
        var cpu = 0.0, gpu = 0.0, ane = 0.0, dram = 0.0
        /// Display engine, media encoders, camera ISP and similar small blocks.
        var otherChip = 0.0
    }

    /// Nil if the library or the Energy Model group isn't available (e.g. Intel Macs).
    init?() {
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func load<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let copyChannels = load("IOReportCopyChannelsInGroup", as: CopyChannelsInGroup.self),
              let createSubscription = load("IOReportCreateSubscription", as: CreateSubscription.self),
              let createSamples = load("IOReportCreateSamples", as: CreateSamples.self),
              let createDelta = load("IOReportCreateSamplesDelta", as: CreateSamplesDelta.self),
              let channelName = load("IOReportChannelGetChannelName", as: ChannelString.self),
              let unitLabel = load("IOReportChannelGetUnitLabel", as: ChannelString.self),
              let integerValue = load("IOReportSimpleGetIntegerValue", as: SimpleIntegerValue.self),
              let channels = copyChannels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        else { return nil }

        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = createSubscription(nil, channels, &subscribed, 0, nil),
              let subscribedChannels = subscribed?.takeRetainedValue()
        else { return nil }

        self.createSamples = createSamples
        self.createDelta = createDelta
        self.channelName = channelName
        self.unitLabel = unitLabel
        self.integerValue = integerValue
        self.subscription = subscription
        self.subscribedChannels = subscribedChannels
    }

    /// Forget the baseline, so the next `read()` starts a fresh interval.
    func reset() { previous = nil }

    /// Average power per component since the previous call; nil on the first call.
    func read() -> Reading? {
        guard let current = createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue() else { return nil }
        let now = ContinuousClock.now
        defer { previous = (current, now) }
        guard let previous, let delta = createDelta(previous.sample, current, nil)?.takeRetainedValue() else { return nil }
        let seconds = now.seconds(since: previous.time)
        guard seconds > 0.2,
              let channels = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }

        var r = Reading()
        for channel in channels {
            let cf = channel as CFDictionary
            guard let name = channelName(cf)?.takeUnretainedValue() as String? else { continue }
            let joules = Double(integerValue(cf, 0)) * Self.joulesPerUnit(unitLabel(cf)?.takeUnretainedValue() as String?)
            guard joules > 0 else { continue }
            let watts = joules / seconds
            // Totals only: per-core and per-cluster channels (EACC_CPU0, PCPUDTL…, "GPU")
            // are already included in these.
            switch name {
            case "CPU Energy": r.cpu += watts
            case "GPU Energy": r.gpu += watts
            case "DRAM": r.dram += watts
            case _ where name.hasPrefix("ANE"): r.ane += watts
            case "DISP", "DISPEXT", "AVE", "ISP", "MSR", "AFR": r.otherChip += watts
            default: break
            }
        }
        return r
    }

    private static func joulesPerUnit(_ unit: String?) -> Double {
        switch unit?.trimmingCharacters(in: .whitespaces) {
        case "mJ": 1e-3
        case "uJ", "µJ": 1e-6
        case "nJ": 1e-9
        case "J": 1
        default: 0
        }
    }
}
