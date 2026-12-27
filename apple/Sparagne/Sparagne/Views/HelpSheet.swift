import SwiftUI

/// Help ▸ Shortcuts and Syntax (⌘?): the quick-add grammar, the menus'
/// shortcuts and the keys of the ledger.
///
/// The first two are read from what the app runs on (`QuickAddGuide`,
/// `AppShortcut`, `LedgerTab`). The keys of the grid are not menu items and
/// are listed here by hand: they are `LedgerGrid.gridKey`'s.
struct HelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FormSheet(AppShortcut.help.title, width: 620) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    FormGroup(String(localized: "Quick Add")) {
                        QuickAddGuideList()
                    }
                    FormGroup(String(localized: "Menus")) {
                        KeyList(keys: HelpKey.menus)
                    }
                    FormGroup(LedgerTab.ledger.label) {
                        KeyList(keys: HelpKey.ledger)
                    }
                    FormGroup(LedgerTab.allocation.label) {
                        KeyList(keys: HelpKey.allocation)
                    }
                }
                .padding(.trailing, 12)
            }
            .frame(height: 460)
        } footer: {
            FormPrimaryButton(title: String(localized: "Close"), role: .cancel) { dismiss() }
        }
    }
}

/// A key, or a few that go together, and what it does.
struct HelpKey: Identifiable {
    let keys: String
    let meaning: String

    var id: String { keys }

    /// Every shortcut of the menus, then the tabs' digits.
    static var menus: [HelpKey] {
        var list = AppShortcut.allCases.map { HelpKey(keys: $0.symbols, meaning: $0.title) }
        list.append(HelpKey(keys: "\u{2318},", meaning: String(localized: "Account & Server\u{2026}")))
        for tab in LedgerTab.allCases {
            list.append(HelpKey(keys: "\u{2318}\(tab.shortcut)", meaning: String(localized: "Go to \(tab.label)")))
        }
        return list
    }

    static var ledger: [HelpKey] {
        [
            HelpKey(keys: "\u{2190} \u{2191} \u{2192} \u{2193}", meaning: String(localized: "Move between the cells")),
            HelpKey(keys: "\u{21E5} \u{21E7}\u{21E5}", meaning: String(localized: "Go to the next or the previous cell")),
            HelpKey(keys: "\u{21A9} F2", meaning: String(localized: "Type into the selected cell; any character replaces what it says")),
            HelpKey(keys: "esc", meaning: String(localized: "Put the cell back as it was, or clear the selection")),
            HelpKey(keys: "\u{232B}", meaning: String(localized: "Delete the selected rows")),
            HelpKey(keys: "\u{2318}\u{232B}", meaning: String(localized: "Delete the selected rows, or the row of the selected cell")),
            HelpKey(keys: "\u{2318}A", meaning: String(localized: "Select every row")),
            HelpKey(keys: String(localized: "\u{2318} click"), meaning: String(localized: "Add a row to the selection, or take it out")),
            HelpKey(keys: String(localized: "\u{21E7} click"), meaning: String(localized: "Extend the selection to a row")),
            HelpKey(keys: "\u{2318}Z \u{21E7}\u{2318}Z", meaning: String(localized: "Undo and redo")),
        ]
    }

    static var allocation: [HelpKey] {
        [HelpKey(keys: "\u{2325}\u{2191} \u{2325}\u{2193}", meaning: String(localized: "Move the open line of the plan"))]
    }
}

/// Key caps in one column, what they do in the other.
private struct KeyList: View {
    let keys: [HelpKey]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(keys) { key in
                HStack(spacing: 12) {
                    KeyCap(text: key.keys)
                        .fixedSize()
                        .frame(width: 90, alignment: .leading)
                    Text(key.meaning)
                        .font(Face.row)
                        .foregroundStyle(Ink.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
