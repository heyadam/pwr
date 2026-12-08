import SwiftUI

/// Exactly what the status item shows. The monitor compares these to decide
/// whether the menu bar needs to update, so jitter in values the label doesn't
/// display never causes a redraw.
struct MenuBarContent: Equatable {
    let symbol: String
    let text: String?

    init(_ snapshot: PowerSnapshot, _ display: MenuBarDisplay) {
        symbol = Self.symbol(for: snapshot)
        let percent = snapshot.percent.map { "\($0)%" }
        let watts = Self.signedWatts(for: snapshot)
        text = switch display {
        case .iconOnly: nil
        case .percent: percent
        case .watts: watts ?? percent
        case .both: [percent, watts].compactMap(\.self).joined(separator: " ")
        }
    }

    /// Direction is the point: "+25W" when power is coming in from the charger,
    /// "−6W" when the battery is draining (on battery, or a charger too weak to keep up).
    /// Whole watts keep the status item from changing width every poll.
    private static func signedWatts(for snapshot: PowerSnapshot) -> String? {
        switch snapshot.state {
        case .onBattery:
            let drain = snapshot.systemLoadWatts ?? snapshot.batteryWatts.map(abs)
            return drain.map { "\u{2212}\(Int($0.rounded()))W" }
        case .drainingOnAC:
            return snapshot.batteryWatts.map { "\u{2212}\(Int(abs($0).rounded()))W" }
        case .charging, .full, .paused, .externalOnly:
            return snapshot.wattsIn.map { "+\(Int($0.rounded()))W" }
        }
    }

    private static func symbol(for snapshot: PowerSnapshot) -> String {
        guard let p = snapshot.percent else { return "powerplug.fill" }
        switch snapshot.state {
        case .externalOnly: return "powerplug.fill"
        case .charging: return "battery.100percent.bolt"
        case .full, .paused: return "powerplug.portrait.fill"
        case .drainingOnAC, .onBattery:
            return switch p {
            case ..<13: "battery.0percent"
            case ..<38: "battery.25percent"
            case ..<63: "battery.50percent"
            case ..<88: "battery.75percent"
            default: "battery.100percent"
            }
        }
    }
}

struct MenuBarLabel: View {
    let snapshot: PowerSnapshot
    @AppStorage(SettingsKey.menuBarDisplay) private var display: MenuBarDisplay = .default

    var body: some View {
        let content = MenuBarContent(snapshot, display)
        HStack(spacing: 3) {
            Image(systemName: content.symbol)
            if let text = content.text {
                Text(text).monospacedDigit()
            }
        }
    }
}
