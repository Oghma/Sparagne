import SwiftUI

/// What the grid makes of a key press, with no SwiftUI state in it.
enum GridKey {
    /// F2, which types into the selected cell as ↩ does.
    static let f2 = KeyEquivalent("\u{F705}")
    /// ⇧⇥, which arrives as its own character rather than as ⇥ with ⇧.
    static let backTab = KeyEquivalent("\u{19}")

    /// ⌫ arrives as U+007F, which a handler for any key gets as it is, not
    /// as `.delete`; ⌦ as `.deleteForward`.
    static func isDelete(_ key: KeyEquivalent) -> Bool {
        key == .delete || key == .deleteForward || key == KeyEquivalent("\u{7F}")
    }

    /// No modifier that changes what the key means: ⇧, ⌥, ⌃ or ⌘.
    static func isPlain(_ press: KeyPress) -> Bool {
        press.modifiers.isDisjoint(with: [.shift, .option, .control, .command])
    }

    /// The arrows and ⇥ with no modifier, and ⇧⇥.
    static func move(for press: KeyPress) -> CursorMove? {
        if press.key == backTab { return .backTab }
        if press.key == .tab {
            if press.modifiers.contains(.shift) { return .backTab }
            return press.modifiers.isDisjoint(with: [.option, .control, .command]) ? .tab : nil
        }
        guard isPlain(press) else { return nil }
        switch press.key {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        default: return nil
        }
    }

    /// A character to type: anything printable, with ⇧ or ⌥ if need be (`@`
    /// is ⌥ò on an Italian keyboard), but not a ⌘ or ⌃ shortcut, and not
    /// the private characters AppKit gives the arrows and function keys.
    static func isTyping(_ press: KeyPress) -> Bool {
        guard press.modifiers.isDisjoint(with: [.command, .control]), !press.characters.isEmpty else { return false }
        return press.characters.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }
}
