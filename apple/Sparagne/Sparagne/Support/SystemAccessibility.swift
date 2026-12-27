import SwiftUI

// What the app does with the choices of System Settings ▸ Accessibility ▸
// Display. Reduce Motion goes through `motion`, Increase Contrast through
// `Ink` (`followsSystemContrast`), Differentiate Without Color through the
// views that would otherwise say something with a color alone.

extension View {
    /// `.animation(_:value:)`, and nothing moving under Reduce Motion: every
    /// animation of the app goes through here.
    func motion<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(Motion(animation: animation, value: value))
    }

    /// Hands Increase Contrast to `Ink`, on the root of each window.
    func followsSystemContrast() -> some View {
        modifier(SystemContrast())
    }
}

private struct Motion<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct SystemContrast: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.onChange(of: contrast, initial: true) { _, contrast in
            DisplaySettings.shared.increasesContrast = contrast == .increased
        }
    }
}
