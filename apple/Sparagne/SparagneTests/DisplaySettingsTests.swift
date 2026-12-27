import Foundation
import Testing

@testable import Sparagne

/// The text size picked in Settings: kept between launches, and a launch
/// without one draws at the sizes the app was designed at.
struct DisplaySettingsTests {
    @Test("With nothing saved, or something unreadable, the text is at its default size")
    func standard() throws {
        let defaults = try TestStore.defaults()
        #expect(DisplaySettings(defaults: defaults).textSize == .standard)
        #expect(TextSize.standard.scale == 1)

        defaults.set("enormous", forKey: DisplaySettings.textSizeKey)
        #expect(DisplaySettings(defaults: defaults).textSize == .standard)
    }

    @Test("The size picked is there at the next launch")
    func kept() throws {
        let defaults = try TestStore.defaults()
        DisplaySettings(defaults: defaults).textSize = .large
        #expect(DisplaySettings(defaults: defaults).textSize == .large)
    }

    @Test("The sizes grow in the order the menu lists them")
    func ordered() {
        let scales = TextSize.allCases.map(\.scale)
        #expect(scales == scales.sorted())
        #expect(Set(scales).count == scales.count)
    }

    @Test("Every state of the sync has a shape of its own, not only a color")
    func syncShapes() {
        let tones: [SyncPillState.Tone] = [.positive, .active, .muted, .negative, .warning]
        #expect(Set(tones.map(SyncPill.symbol)).count == tones.count)
    }
}
