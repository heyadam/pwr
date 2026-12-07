import ServiceManagement
import SwiftUI

enum MenuBarDisplay: String, CaseIterable, Identifiable {
    case both, percent, watts, iconOnly
    static let `default`: MenuBarDisplay = .both

    var id: String { rawValue }
    var showsWatts: Bool { self == .both || self == .watts }

    /// The current setting, for code outside SwiftUI views.
    static var current: MenuBarDisplay {
        UserDefaults.standard.string(forKey: SettingsKey.menuBarDisplay).flatMap(Self.init(rawValue:)) ?? .default
    }

    var title: String {
        switch self {
        case .both: "Percentage & Watts"
        case .percent: "Percentage"
        case .watts: "Watts"
        case .iconOnly: "Icon Only"
        }
    }
}

enum SettingsKey {
    static let menuBarDisplay = "menuBarDisplay"
}

enum LaunchAtLogin {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    /// Applies the change and returns the resulting status, so the UI reflects
    /// what actually happened rather than what was requested.
    @discardableResult
    static func set(_ enabled: Bool) -> SMAppService.Status {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Pwr: launch at login change failed: \(error.localizedDescription)")
        }
        let result = status
        if enabled, result == .requiresApproval { openSettings() }
        return result
    }

    static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
