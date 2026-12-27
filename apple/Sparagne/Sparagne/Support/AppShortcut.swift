import SwiftUI

/// The menus' keyboard shortcuts, said once: the menu items take their keys
/// from here (`SparagneApp`), and whatever prints a shortcut its `symbols`.
///
/// None of them may take a key a text field or the system already gives a
/// meaning to: ⇧⌘V and ⌥⇧⌘V paste without the style, ⌘E uses the selection to
/// find, ⌘W and ⌥⌘W close windows, ⌥⌘D hides the Dock. The tabs' ⌘1 to ⌘6 are
/// `LedgerTab.shortcut`.
enum AppShortcut: CaseIterable, Identifiable {
    case quickAdd
    case commandPalette
    case duplicateLastRow
    case find
    case previousMonth
    case nextMonth
    case showDeleted
    case showTransfers
    case showWalletColumn
    case importStatement
    case exportCSV
    case manage
    case setup
    /// The system's own item, which the `Settings` scene puts in the app menu.
    case settings
    case help

    var id: Self { self }

    var key: KeyEquivalent {
        switch self {
        case .quickAdd: "k"
        case .commandPalette: "p"
        case .duplicateLastRow: "d"
        case .find: "f"
        case .previousMonth: .leftArrow
        case .nextMonth: .rightArrow
        case .showDeleted: "v"
        case .showTransfers: "t"
        case .showWalletColumn: "c"
        case .importStatement: "i"
        case .exportCSV: "e"
        case .manage: "m"
        case .setup: "c"
        case .settings: ","
        case .help: "?"
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .quickAdd, .duplicateLastRow, .find, .settings, .help:
            [.command]
        case .commandPalette, .showTransfers, .importStatement, .manage, .setup:
            [.command, .shift]
        case .previousMonth, .nextMonth, .showDeleted, .showWalletColumn, .exportCSV:
            [.command, .option]
        }
    }

    /// The menu item's words.
    var title: String {
        switch self {
        case .quickAdd: String(localized: "Quick Add\u{2026}")
        case .commandPalette: String(localized: "Command Palette\u{2026}")
        case .duplicateLastRow: String(localized: "Duplicate Last Row")
        case .find: String(localized: "Find\u{2026}")
        case .previousMonth: String(localized: "Previous Month")
        case .nextMonth: String(localized: "Next Month")
        case .showDeleted: String(localized: "Show Deleted")
        case .showTransfers: String(localized: "Show Transfers")
        case .showWalletColumn: String(localized: "Show Wallet Column")
        case .importStatement: String(localized: "Import Statement\u{2026}")
        case .exportCSV: String(localized: "Export CSV\u{2026}")
        case .manage: String(localized: "Manage\u{2026}")
        case .setup: String(localized: "Wallets, Flows & Categories\u{2026}")
        case .settings: String(localized: "Settings\u{2026}")
        case .help: String(localized: "Shortcuts and Syntax")
        }
    }

    /// `"⌥⌘E"`: the keys as a menu draws them, for a key cap.
    var symbols: String {
        var text = ""
        if modifiers.contains(.option) { text += "\u{2325}" }
        if modifiers.contains(.shift) { text += "\u{21E7}" }
        if modifiers.contains(.command) { text += "\u{2318}" }
        return text + keySymbol
    }

    /// Edit ▸ Undo, the system's.
    static let undoSymbols = "\u{2318}Z"

    /// `text` and the keys after it, for the tooltip of a control that has a
    /// shortcut.
    func tip(_ text: String) -> String { "\(text) (\(symbols))" }

    private var keySymbol: String {
        if key == .leftArrow { return "\u{2190}" }
        if key == .rightArrow { return "\u{2192}" }
        return String(key.character).uppercased()
    }
}

extension View {
    /// The menu item's keys, from the one place that says them.
    func appShortcut(_ shortcut: AppShortcut) -> some View {
        keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    }
}
