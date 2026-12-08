import ServiceManagement
import SwiftUI

struct PopoverView: View {
    let monitor: PowerMonitor
    /// Off only for offscreen rendering (ImageRenderer can't draw AppKit views).
    var tracksWindow = true
    private var s: PowerSnapshot { monitor.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hero
            Divider()
            powerSection
            Divider()
            UsingPowerSection(report: monitor.energy, systemLoad: s.systemLoadWatts)
            if s.hasBattery {
                Divider()
                SessionChart(session: monitor.sessionSummary, chargerRating: s.adapterWatts)
                Divider()
                batterySection
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 316)
        .animation(.smooth(duration: 0.3), value: s.state)
        .animation(.smooth(duration: 0.3), value: s.percent)
        .background {
            if tracksWindow { WindowVisibilityReader { monitor.isPanelOpen = $0 } }
        }
    }

    // MARK: - Hero

    @ViewBuilder private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if let p = s.percent {
                    Text("\(p)")
                        .font(.system(size: 46, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText(value: Double(p)))
                    Text("%")
                        .font(.system(size: 22, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                } else {
                    Text("AC Power")
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                }
                Spacer()
                statusGlyph
            }
            .monospacedDigit()

            if let p = s.percent {
                LevelBar(fraction: Double(p) / 100, tint: levelTint)
            }

            Text(statusLine)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .contentTransition(.interpolate)
        }
    }

    private var statusGlyph: some View {
        let (name, style): (String, AnyShapeStyle) = switch s.state {
        case .charging: ("bolt.fill", AnyShapeStyle(Color.green))
        case .drainingOnAC: ("exclamationmark.triangle.fill", AnyShapeStyle(Color.orange))
        case .full, .paused, .externalOnly: ("powerplug.portrait.fill", AnyShapeStyle(.tertiary))
        case .onBattery: ("battery.75percent", AnyShapeStyle(.tertiary))
        }
        return Image(systemName: name)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(style)
            .symbolEffect(.pulse, options: .repeat(.continuous), isActive: s.state == .charging)
            .contentTransition(.symbolEffect(.replace))
    }

    private var levelTint: Color {
        guard let p = s.percent else { return .accentColor }
        switch s.state {
        case .charging, .full: return .green
        case .drainingOnAC: return .orange
        default: break
        }
        if p <= 10 { return .red }
        if p <= 20 { return .orange }
        return .primary
    }

    private var timeLeft: String {
        s.minutesToEmpty.map { "\(Format.duration(minutes: $0)) left" } ?? "Calculating…"
    }

    private var statusLine: String {
        switch s.state {
        case .externalOnly: "Running on external power"
        case .charging:
            "Charging · " + (s.minutesToFull.map { "Full in \(Format.duration(minutes: $0))" } ?? "Calculating…")
        case .full: "Fully charged"
        case .paused: "Plugged in · Charging paused"
        case .drainingOnAC: "Charger can't keep up · Draining"
        case .onBattery: "On battery · " + timeLeft
        }
    }

    // MARK: - Power

    @ViewBuilder private var powerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Power")

            if s.isPluggedIn {
                if let w = s.adapterWatts {
                    StatRow(label: s.adapterIsWireless ? "Wireless charger" : "Charger",
                            value: "\(w) W",
                            detail: negotiated)
                }
                if let w = s.wattsIn {
                    StatRow(label: "Drawing", value: Format.watts(w))
                }
            } else if s.hasBattery {
                StatRow(label: "Source", value: "Battery")
            }
            if let w = s.systemLoadWatts {
                StatRow(label: "System using", value: Format.watts(w))
            }
            if s.hasBattery, let w = s.batteryWatts, abs(w) >= 0.05 {
                StatRow(label: "Battery",
                        value: Format.watts(w, signed: true),
                        valueStyle: w > 0 ? AnyShapeStyle(Color.green) : AnyShapeStyle(.primary))
            }

        }
    }

    private var negotiated: String? {
        guard let v = s.adapterVolts, let a = s.adapterAmps else { return nil }
        return "\(Format.volts(v)) · \(Format.amps(a))"
    }

    // MARK: - Battery

    @ViewBuilder private var batterySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Battery")
            if let h = s.healthPercent {
                StatRow(label: "Health", value: "\(h)%",
                        valueStyle: h < 80 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary))
            }
            if let c = s.cycleCount {
                StatRow(label: "Cycles", value: "\(c)")
            }
            if let cur = s.currentCapacity_mAh, let full = s.fullChargeCapacity_mAh {
                StatRow(label: "Capacity", value: "\(full.formatted()) mAh", detail: "\(cur.formatted()) /")
            }
            if let t = s.temperatureC {
                StatRow(label: "Temperature",
                        value: Measurement(value: t, unit: UnitTemperature.celsius)
                            .formatted(.measurement(width: .abbreviated, usage: .weather,
                                                    numberFormatStyle: .number.precision(.fractionLength(0)))))
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            SettingsMenu()
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pieces

private struct LevelBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(6, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 6)
    }
}

private struct SettingsMenu: View {
    @AppStorage(SettingsKey.menuBarDisplay) private var display: MenuBarDisplay = .default
    /// Mirrors SMAppService's status; re-read every time the menu opens and after each change.
    @State private var loginStatus = LaunchAtLogin.status

    var body: some View {
        Menu {
            Picker("Menu Bar Shows", selection: $display) {
                ForEach(MenuBarDisplay.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Launch at Login", isOn: Binding(
                get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                set: { loginStatus = LaunchAtLogin.set($0) }
            ))
            if loginStatus == .requiresApproval {
                Button("Allow in Login Items…") { LaunchAtLogin.openSettings() }
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .simultaneousGesture(TapGesture().onEnded { loginStatus = LaunchAtLogin.status })
        .onAppear { loginStatus = LaunchAtLogin.status }
    }
}
