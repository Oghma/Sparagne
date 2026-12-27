import SwiftUI

extension EnvironmentValues {
    /// The window is narrower than its layout was drawn for: the side panels
    /// fold away, cards side by side go one over the other, and the top bar
    /// says less (`LedgerWindow` sets it).
    @Entry var isCompactWindow = false
}

/// How wide the window has to be, at the text size picked in Settings.
enum WindowWidth {
    /// The narrowest that shows everything at once: a sheet beside its panel.
    static var full: CGFloat { Metrics.scaled(1176) }
    /// The narrowest at all: the same sheet with its panel folded.
    static var minimum: CGFloat { Metrics.scaled(900) }
    /// The strip a folded panel leaves (`SidePanelLayout`).
    static let handle: CGFloat = 22
}

/// A sheet with a panel at its right: the Mastro's figures, an inspector.
///
/// In a compact window the panel folds behind a narrow handle, and the handle
/// opens it over the sheet rather than beside it, so the sheet's columns never
/// get less than they need. The panel is one and the same view all along: what
/// is being typed in an inspector is still there when it folds and when the
/// window grows back.
struct SidePanelLayout<Main: View, Side: View>: View {
    /// The panel's, without the hairline on its left.
    let width: CGFloat
    /// How many times the user picked in the sheet what the panel is about:
    /// each pick opens the folded panel, or the click would seem to do
    /// nothing.
    var picks = 0
    @ViewBuilder var main: Main
    @ViewBuilder var side: Side

    @Environment(\.isCompactWindow) private var compact
    /// Only in a compact window; a wide one always shows the panel.
    @State private var isOpen = false

    var body: some View {
        let shown = isOpen || !compact
        main
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.trailing, compact ? WindowWidth.handle : width + 1)
            .overlay(alignment: .trailing) {
                HStack(spacing: 0) {
                    if compact { handle }
                    HStack(spacing: 0) {
                        Rectangle().fill(Ink.line).frame(width: 1)
                        side.frame(width: width)
                    }
                    .frame(width: shown ? width + 1 : 0, alignment: .leading)
                    .clipped()
                    // Folded, it takes no click, no key and no VoiceOver stop.
                    .allowsHitTesting(shown)
                    .disabled(!shown)
                    .accessibilityHidden(!shown)
                }
            }
            .onChange(of: picks) { _, _ in if compact { isOpen = true } }
            .onChange(of: compact) { _, compact in
                // Narrowed again later, the window starts with the sheet.
                if !compact { isOpen = false }
            }
    }

    private var handle: some View {
        let label = isOpen ? String(localized: "Hide the side panel") : String(localized: "Show the side panel")
        return Button {
            isOpen.toggle()
        } label: {
            Image(systemName: isOpen ? "chevron.right" : "chevron.left")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Ink.text2)
                .frame(width: WindowWidth.handle)
                .frame(maxHeight: .infinity)
                .background(Ink.bg)
                .overlay(alignment: .leading) { Rectangle().fill(Ink.line).frame(width: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
