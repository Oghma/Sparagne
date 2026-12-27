import SwiftUI

extension View {
    /// What a control does, in a sentence: a tooltip under the pointer, with
    /// the control's keys after it, and VoiceOver's hint, which leaves the
    /// keys to the menu item.
    func explained(_ text: String, _ shortcut: AppShortcut? = nil) -> some View {
        help(shortcut?.tip(text) ?? text)
            .accessibilityHint(text)
    }
}
