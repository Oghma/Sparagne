import Foundation
import Testing

@testable import Sparagne

/// The choices of Settings the views read (`AppPreferences`), kept between
/// launches.
struct AppPreferencesTests {
    @Test("The list of quick-add symbols is closed until it is opened, and stays as it was left")
    func quickAddGuide() throws {
        let defaults = try TestStore.defaults()
        #expect(!AppPreferences(defaults: defaults).showsQuickAddGuide)

        AppPreferences(defaults: defaults).showsQuickAddGuide = true
        #expect(AppPreferences(defaults: defaults).showsQuickAddGuide)

        AppPreferences(defaults: defaults).showsQuickAddGuide = false
        #expect(!AppPreferences(defaults: defaults).showsQuickAddGuide)
    }
}
