import Foundation
import Observation

/// The choices of Settings that only the app's own views read, kept between
/// launches in `UserDefaults`. What has a home of its own stays there: the
/// text size (`DisplaySettings`), the reminders, the backups, what the
/// Mastro shows (`AppStore`, which the menus flip too) and each vault's default
/// wallet (`AppStore.chosenWalletId`).
@Observable
final class AppPreferences {
    static let shared = AppPreferences()

    static let openingTabKey = "openingTab"
    static let searchScopeKey = "searchScope"
    static let quickAddGuideKey = "showsQuickAddGuide"
    /// Named when the coins alone had a price to ask for.
    static let holdingPricesKey = "updatesCoinPrices"

    @ObservationIgnored private let defaults: UserDefaults

    /// The tab the window opens on; `-SparagneTab` wins over it.
    var openingTab: LedgerTab {
        didSet { defaults.set(openingTab.rawValue, forKey: Self.openingTabKey) }
    }

    /// How far the Mastro's search looks at each launch.
    var searchScope: SearchScope {
        didSet { defaults.set(searchScope.rawValue, forKey: Self.searchScopeKey) }
    }

    /// The ⌘K panel opens with its list of symbols. Off to start with, since
    /// the panel's own controls write every symbol; the `?` beside the field
    /// opens it, and it is there again the next time.
    var showsQuickAddGuide: Bool {
        didSet { defaults.set(showsQuickAddGuide, forKey: Self.quickAddGuideKey) }
    }

    /// The Patrimonio asks the investments' prices by itself (`PriceSource`).
    var updatesHoldingPrices: Bool {
        didSet { defaults.set(updatesHoldingPrices, forKey: Self.holdingPricesKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        openingTab = defaults.string(forKey: Self.openingTabKey).flatMap(LedgerTab.init(rawValue:)) ?? .summary
        searchScope = defaults.string(forKey: Self.searchScopeKey).flatMap(SearchScope.init(rawValue:)) ?? .month
        showsQuickAddGuide = defaults.bool(forKey: Self.quickAddGuideKey)
        updatesHoldingPrices = defaults.object(forKey: Self.holdingPricesKey) as? Bool ?? true
    }
}
