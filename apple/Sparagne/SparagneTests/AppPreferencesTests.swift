import Foundation
import Testing

@testable import Sparagne

/// The choices of Settings the views read (`AppPreferences`), kept between
/// launches.
struct AppPreferencesTests {
    @Test("The opening tab and the search's scope are kept, and start on the Riepilogo and the month")
    func ledgerChoices() throws {
        let defaults = try TestStore.defaults()
        let first = AppPreferences(defaults: defaults)
        #expect(first.openingTab == .summary)
        #expect(first.searchScope == .month)

        first.openingTab = .ledger
        first.searchScope = .all
        let second = AppPreferences(defaults: defaults)
        #expect(second.openingTab == .ledger)
        #expect(second.searchScope == .all)

        // A tab another version had is no tab.
        defaults.set("budget", forKey: AppPreferences.openingTabKey)
        defaults.set("decade", forKey: AppPreferences.searchScopeKey)
        #expect(AppPreferences(defaults: defaults).openingTab == .summary)
        #expect(AppPreferences(defaults: defaults).searchScope == .month)
    }

    @Test("Set before the vault is loaded, as a launch does, they change nothing of what is loaded")
    func atLaunch() async throws {
        let defaults = try TestStore.defaults()
        let core = try CoreActor.inMemory(author: "matteo")
        let before = try TestStore.fresh(on: core, defaults: defaults)
        await before.bootstrap()
        await before.createVault(name: "Casa", walletName: "Conto", openingBalance: 1_000)

        let store = try TestStore.fresh(on: core, defaults: defaults)
        store.tab = .ledger
        store.searchScope = .all
        await store.bootstrap()
        await store.settle()
        #expect(store.currentVault?.name == "Casa")
        #expect(store.summary != nil)
        #expect(store.tab == .ledger && store.searchScope == .all)
        #expect(!store.showsSearchResults)
    }

    @Test("Each pane of Settings has its own name and symbol")
    func panes() {
        #expect(Set(SettingsPane.allCases.map(\.label)).count == SettingsPane.allCases.count)
        #expect(Set(SettingsPane.allCases.map(\.symbol)).count == SettingsPane.allCases.count)
        #expect(SettingsNavigation().pane == .general)
    }

    @Test("The list of quick-add symbols is closed until it is opened, and stays as it was left")
    func quickAddGuide() throws {
        let defaults = try TestStore.defaults()
        #expect(!AppPreferences(defaults: defaults).showsQuickAddGuide)

        AppPreferences(defaults: defaults).showsQuickAddGuide = true
        #expect(AppPreferences(defaults: defaults).showsQuickAddGuide)

        AppPreferences(defaults: defaults).showsQuickAddGuide = false
        #expect(!AppPreferences(defaults: defaults).showsQuickAddGuide)
    }

    @Test("The investments' prices are asked by themselves until that is turned off")
    func holdingPrices() throws {
        let defaults = try TestStore.defaults()
        #expect(AppPreferences(defaults: defaults).updatesHoldingPrices)
        AppPreferences(defaults: defaults).updatesHoldingPrices = false
        #expect(!AppPreferences(defaults: defaults).updatesHoldingPrices)
    }
}
