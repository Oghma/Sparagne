import SwiftUI

extension View {
    /// What a control does, or what to type in it, in a sentence: a tooltip
    /// under the pointer, with the control's keys after it, and VoiceOver's
    /// hint, which leaves the keys to the menu item. After an
    /// `accessibilityElement(children: .ignore)`, which starts a new element
    /// and would drop the hint.
    func explained(_ text: String, _ shortcut: AppShortcut? = nil) -> some View {
        help(shortcut?.tip(text) ?? text)
            .accessibilityHint(text)
    }

    /// `explained` only where there is something to say. The two branches
    /// are two views: not for a text that comes and goes around a field
    /// being typed into, which would lose the caret.
    @ViewBuilder
    func explained(ifAny text: String?) -> some View {
        if let text { explained(text) } else { self }
    }
}
