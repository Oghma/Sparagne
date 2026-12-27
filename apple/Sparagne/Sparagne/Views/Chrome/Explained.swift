import SwiftUI

extension View {
    /// What a control does, or what to type in it, in one sentence: the
    /// tooltip on hover and VoiceOver's hint. After an
    /// `accessibilityElement(children: .ignore)`, which starts a new element
    /// and would drop the hint.
    func explained(_ text: String) -> some View {
        help(text).accessibilityHint(text)
    }

    /// `explained` only where there is something to say. The two branches
    /// are two views: not for a text that comes and goes around a field
    /// being typed into, which would lose the caret.
    @ViewBuilder
    func explained(ifAny text: String?) -> some View {
        if let text { explained(text) } else { self }
    }
}
