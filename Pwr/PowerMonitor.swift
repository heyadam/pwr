import AppKit
import Foundation
import IOKit.ps
import Observation
import os

/// Owns the latest `PowerSnapshot`, the current charge session (for the graph),
/// and the refresh schedule.
///
/// Cadence:
/// - panel open: every 2 s, everything published
/// - menu bar shows watts: every 5 s
/// - otherwise: every 15 s, only to feed the session graph; the published
///   snapshot changes only when the menu bar's text or icon would change
///
/// The session graph is published (`sessionSummary`) only while the panel is
/// open, when it opens, or at a session boundary, so a closed panel isn't
/// re-rendered on every poll.
/// - no battery: rarely; plug events come from IOPS notifications anyway
@MainActor
@Observable
final class PowerMonitor {
    private(set) var snapshot: PowerSnapshot
    private(set) var sessionSummary: ChargeSession.Summary
    /// Per-component and per-app power. Only measured while the panel is open.
    private(set) var energy: EnergyReport?
    @ObservationIgnored private let energySampler = EnergySampler()
    @ObservationIgnored private var energyLoop: Task<Void, Never>?

    /// The live recorder. Not observed: it changes on every poll.
    @ObservationIgnored private var session: ChargeSession
    /// The session that just ended, kept briefly so a cable blip can resume it.
    @ObservationIgnored private var endedSession: (session: ChargeSession, at: Date)?
    private static let blipWindow: TimeInterval = 60
    private static let saveInterval: TimeInterval = 10 * 60

    var isPanelOpen = false {
        didSet {
            guard isPanelOpen != oldValue else { return }
            Self.log.debug("panel \(self.isPanelOpen ? "opened" : "closed", privacy: .public)")
            if isPanelOpen { refresh(force: true) }
            restartLoop()
            restartEnergyLoop()
        }
    }

    private static let log = Logger(subsystem: "app.pwr.Pwr", category: "monitor")
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var followUp: Task<Void, Never>?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var smoother = PowerSmoother()

    init() {
        var smoother = PowerSmoother()
        let now = PowerSnapshot.read() ?? .noBattery
        snapshot = smoother.smooth(now)
        self.smoother = smoother
        let session = ChargeSession.loadSaved().flatMap { $0.canResume(onAC: now.isPluggedIn) ? $0 : nil }
            ?? ChargeSession(start: .now, onAC: now.isPluggedIn, observedStart: false)
        self.session = session
        sessionSummary = session.summary()
        lastSave = .now
        record(snapshot)
        publishSession()
        observePowerSourceChanges()

        // Save synchronously when quitting or sleeping; otherwise only every 10 min
        // and at session boundaries.
        let saveNow: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.session.save() }
        }
        observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                   object: nil, queue: .main, using: saveNow),
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                              object: nil, queue: .main, using: saveNow),
        ]
        restartLoop()
    }

    isolated deinit {
        energyLoop?.cancel()
        session.save()
        observers.forEach {
            NotificationCenter.default.removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        loop?.cancel()
        followUp?.cancel()
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            CFRunLoopSourceInvalidate(runLoopSource)
        }
    }

    private var labelShowsWatts: Bool {
        MenuBarDisplay.current.showsWatts
    }

    /// Reads the battery. With `force` (or while the panel is open) every change is
    /// published; otherwise only changes that alter the menu bar's text or icon.
    /// The session records raw readings; what's shown is the 10 s rolling average.
    func refresh(force: Bool = false) {
        guard let raw = PowerSnapshot.read() else { return } // transient failure: keep last value
        record(raw)
        let next = smoother.smooth(raw)
        if force || isPanelOpen {
            if next != snapshot { snapshot = next }
        } else {
            let display = MenuBarDisplay.current
            if MenuBarContent(next, display) != MenuBarContent(snapshot, display) {
                snapshot = next
            }
        }
    }

    // MARK: - Scheduling

    private var interval: Duration {
        if isPanelOpen { return .seconds(2) }
        if !snapshot.hasBattery { return .seconds(120) }
        return labelShowsWatts ? .seconds(5) : .seconds(15)
    }

    private func restartLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                // Re-evaluated each pass so a settings change takes effect on the next tick.
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval, tolerance: interval / 4)
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    /// Instant updates when the charger is plugged / unplugged or the source changes.
    /// The monitor removes and invalidates the source in `deinit`, so the unretained
    /// context pointer can never outlive it.
    private func observePowerSourceChanges() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.powerSourceChanged() }
        }, context)?.takeRetainedValue() else { return }
        // Common modes so events still arrive while a menu is tracking.
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
    }

    private func powerSourceChanged() {
        refresh(force: true)
        // Adapter details and telemetry can lag the plug event; check again shortly.
        followUp?.cancel()
        followUp = Task { [weak self] in
            for delay in [1, 3] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.refresh(force: true)
            }
        }
    }

    // MARK: - Energy breakdown

    /// While the panel is open: take a baseline, publish the first reading after
    /// ~1 s, then every 2 s. The sampling itself runs on the sampler's actor.
    private func restartEnergyLoop() {
        energyLoop?.cancel()
        guard isPanelOpen else { return }
        let sampler = energySampler
        energyLoop = Task { [weak self] in
            await sampler.reset()
            _ = await sampler.sample()
            var delay: Duration = .seconds(1)
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                if let report = await sampler.sample(), !Task.isCancelled {
                    self?.energy = report
                }
                delay = .seconds(2)
            }
        }
    }

    // MARK: - Session

    private func record(_ s: PowerSnapshot) {
        guard s.hasBattery else { return }
        let now = Date()
        if s.isPluggedIn != session.onAC {
            if let ended = endedSession, ended.session.onAC == s.isPluggedIn,
               now.timeIntervalSince(ended.at) < Self.blipWindow {
                // A brief blip (cable bump, MagSafe reseat): carry on with the
                // previous session, with a gap where the blip was.
                session = ended.session
                session.markGap()
                endedSession = nil
            } else {
                endedSession = (session, now)
                session = ChargeSession(start: now, onAC: s.isPluggedIn, observedStart: true)
            }
            session.saveInBackground()
            lastSave = now
            publishSession()
        }
        session.append(.init(date: now, wattsIn: s.wattsIn, systemLoad: s.systemLoadWatts,
                             batteryWatts: s.batteryWatts, percent: s.percent))
        if now.timeIntervalSince(lastSave) > Self.saveInterval {
            session.saveInBackground()
            lastSave = now
        }
        if isPanelOpen { publishSession() }
    }

    private func publishSession() {
        let next = session.summary()
        if next != sessionSummary { sessionSummary = next }
    }

    #if DEBUG
    func debugSetEnergy(_ report: EnergyReport?) { energy = report }

    func debugReplaceSession(_ session: ChargeSession) {
        self.session = session
        publishSession()
    }
    #endif
}
