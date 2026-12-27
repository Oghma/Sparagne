import Testing

@testable import Sparagne

/// The menus' keyboard shortcuts (`AppShortcut`), checked without a menu.
struct AppShortcutTests {
    @Test("No two menu items share their keys, the tabs' ⌘1 to ⌘6 included")
    func noClashes() {
        let all = AppShortcut.allCases.map(\.symbols) + LedgerTab.allCases.map { "⌘\($0.shortcut)" }
        #expect(Set(all).count == all.count)
    }

    @Test("None takes a key that text fields, windows or the system already use")
    func systemKeysStayFree() {
        let taken: Set<String> = [
            "⌘A", "⌘C", "⌘E", "⌘G", "⌘H", "⌘M", "⌘N", "⌘Q", "⌘V", "⌘W", "⌘X", "⌘Z",
            "⇧⌘G", "⇧⌘V", "⇧⌘W", "⇧⌘Z", "⌥⇧⌘V",
            "⌥⌘D", "⌥⌘H", "⌥⌘M", "⌥⌘W",
        ]
        #expect(AppShortcut.allCases.filter { taken.contains($0.symbols) }.isEmpty)
    }

    @Test("The symbols read as a menu writes them")
    func symbols() {
        #expect(AppShortcut.quickAdd.symbols == "⌘K")
        #expect(AppShortcut.commandPalette.symbols == "⇧⌘P")
        #expect(AppShortcut.exportCSV.symbols == "⌥⌘E")
        #expect(AppShortcut.showDeleted.symbols == "⌥⌘V")
        #expect(AppShortcut.showWalletColumn.symbols == "⌥⌘C")
        #expect(AppShortcut.previousMonth.symbols == "⌥⌘←")
    }
}
