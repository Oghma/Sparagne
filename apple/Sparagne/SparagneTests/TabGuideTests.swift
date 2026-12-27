import Testing

@testable import Sparagne

/// What the Help page and the tab bar's tooltips say of each tab (`TabGuide`).
struct TabGuideTests {
    @Test("Every tab has a purpose of its own and two or three things to do")
    func everyTab() {
        #expect(Set(LedgerTab.allCases.map(\.purpose)).count == LedgerTab.allCases.count)
        for tab in LedgerTab.allCases {
            #expect(!tab.purpose.isEmpty)
            #expect((2...3).contains(tab.steps.count), "\(tab)")
            #expect(Set(tab.steps).count == tab.steps.count)
        }
    }

    @Test("A tooltip ends with the keys the menu has")
    func tips() {
        #expect(AppShortcut.settings.tip("Settings") == "Settings (⌘,)")
        #expect(AppShortcut.help.tip("Help") == "Help (⌘?)")
        #expect(LedgerTab.setup.symbols == "⌘6")
    }
}
