import Foundation
import Observation

/// The choices of Settings that only the app's own views read, kept between
/// launches in `UserDefaults`. What has a home of its own stays there: the
/// text size (`DisplaySettings`), the reminders, the backups, and what the
/// Mastro shows (`AppStore`, which the menus flip too).
@Observable
final class AppPreferences {
    static let shared = AppPreferences()

    static let quickAddGuideKey = "showsQuickAddGuide"

    @ObservationIgnored private let defaults: UserDefaults

    /// The ⌘K panel opens with its list of symbols. Off to start with, since
    /// the panel's own controls write every symbol; the `?` beside the field
    /// opens it, and it is there again the next time.
    var showsQuickAddGuide: Bool {
        didSet { defaults.set(showsQuickAddGuide, forKey: Self.quickAddGuideKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsQuickAddGuide = defaults.bool(forKey: Self.quickAddGuideKey)
    }
}
