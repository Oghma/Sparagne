import CoreGraphics
import Testing

@testable import Sparagne

/// How narrow the window goes (`WindowWidth`).
struct WindowWidthTests {
    @Test("With the panel folded, the narrowest window leaves a sheet no less than the full one does beside it")
    func foldingMakesRoom() {
        let folded = WindowWidth.minimum - WindowWidth.handle
        for panel in [SummaryPanel.width, RecurringTab.inspectorWidth, WealthTab.inspectorWidth] {
            #expect(folded >= WindowWidth.full - (panel + 1))
        }
    }
}
