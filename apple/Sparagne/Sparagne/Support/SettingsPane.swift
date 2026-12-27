import Foundation
import Observation

/// The panes of the Settings window, in the order of its toolbar.
enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, appearance, reminders, backups, account

    var id: Self { self }

    var label: String {
        switch self {
        case .general: String(localized: "General")
        case .appearance: String(localized: "Appearance")
        case .reminders: String(localized: "Reminders")
        case .backups: String(localized: "Backups")
        // The words the messages and the sync popover send there with.
        case .account: String(localized: "Account & Server")
        }
    }

    /// The SF Symbol of its button.
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "textformat.size"
        case .reminders: "bell"
        case .backups: "externaldrive"
        case .account: "person.crop.circle"
        }
    }
}

/// Which pane is on screen. Written before `openSettings()` by a button that
/// is about one of them (Connect a Server…), which takes no argument; the
/// others find the window where it was left.
@Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()

    var pane: SettingsPane = .general
}
