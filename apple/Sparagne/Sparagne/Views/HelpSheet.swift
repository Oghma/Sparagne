import SwiftUI

/// Help ▸ Shortcuts and Syntax (⌘?), and the `?` of the top bar: what to do on
/// each tab, opened on the one on screen, then the quick-add grammar, the
/// menus' shortcuts and the keys of the ledger.
///
/// The first three are read from what the app runs on (`TabGuide`,
/// `QuickAddGuide`, `AppShortcut`, `LedgerTab`). The keys of the grid are not menu items and
/// are listed here by hand: they are `LedgerGrid.gridKey`'s.
struct HelpSheet: View {
    @State private var tab: LedgerTab

    @Environment(\.dismiss) private var dismiss

    init(tab: LedgerTab) {
        _tab = State(initialValue: tab)
    }

    var body: some View {
        FormSheet(String(localized: "Help"), width: 620) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    FormGroup(String(localized: "What to do here")) {
                        TabHelp(tab: $tab)
                    }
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
                .explained(String(localized: "Close this page; it opens again from the ? at the top"), .help)
        }
    }
}

/// The tabs, and what the one picked is for.
private struct TabHelp: View {
    @Binding var tab: LedgerTab

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SegmentedStrip(
                options: LedgerTab.allCases,
                selection: $tab,
                label: { $0.label },
                name: String(localized: "Tabs"),
                tip: { $0.purpose }
            )
            Text(tab.purpose)
                .font(Face.ui(13, .medium))
                .foregroundStyle(Ink.text)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(tab.steps, id: \.self) { step in
                Text(step)
                    .font(Face.row)
                    .foregroundStyle(Ink.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        for tab in LedgerTab.allCases {
            list.append(HelpKey(keys: tab.symbols, meaning: String(localized: "Go to \(tab.label)")))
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
