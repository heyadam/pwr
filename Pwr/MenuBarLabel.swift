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
        // Plugged in: power from the charger. On battery: what the Mac is using.
        // Whole watts keep the status item from changing width every poll.
        let watts = (snapshot.isPluggedIn ? snapshot.wattsIn
                                          : snapshot.systemLoadWatts ?? snapshot.batteryWatts.map(abs))
            .map { "\(Int($0.rounded()))W" }
        text = switch display {
        case .iconOnly: nil
        case .percent: percent
        case .watts: watts ?? percent
        case .both: [percent, watts].compactMap(\.self).joined(separator: " ")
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
