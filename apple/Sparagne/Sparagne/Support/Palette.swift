import SwiftUI

/// The window's fixed dark palette.
///
/// These are constants, not system colors: the window forces `.dark` and
/// paints its own ground, because the ledger is a designed surface (a dark
/// finance terminal) rather than a document that should follow the system
/// tint. Grounds step up in lightness from `bg` to `hi`; amber (`accent`) is
/// reserved for interaction, so a number never looks clickable by color alone.
///
/// Under Increase Contrast the quiet ones, the lines and the secondary text,
/// come up in lightness; the grounds stay, and the rest already stands out on
/// them.
nonisolated enum Ink {
    /// A color meant to recede, and what it is under Increase Contrast.
    private static func dim(_ standard: UInt32, increased: UInt32) -> Color {
        Color(hex: DisplaySettings.shared.increasesContrast ? increased : standard)
    }

    /// The window chrome bars (toolbar, tab bar, status bar).
    static let bg = Color(hex: 0x0A0A0B)
    /// The main content ground, one step above the chrome.
    static let sheet = Color(hex: 0x0E0E10)
    /// A card on the sheet.
    static let card = Color(hex: 0x131316)
    /// One step above `card`, for a hovered or focused row.
    static let raised = Color(hex: 0x1B1B20)
    /// The selected segment of a segmented control.
    static var hi: Color { dim(0x2A2A31, increased: 0x3C3C46) }
    /// Hairlines and card borders.
    static var line: Color { dim(0x1E1E23, increased: 0x4A4A54) }
    /// Stronger borders: control outlines, key caps.
    static var line2: Color { dim(0x2B2B32, increased: 0x6E6E7A) }
    /// The hairline between table rows, fainter than `line`.
    static var rowLine: Color { dim(0x18181C, increased: 0x34343C) }
    /// The faint track under a category's share bar.
    static var track: Color { dim(0x222228, increased: 0x44444E) }
    /// A panel floating over the window, ⌘K's and the sync popover's: a
    /// step above the cards.
    static let float = Color(hex: 0x17171B)
    static let text = Color(hex: 0xEDEDEF)
    /// Secondary text: values that support a heading.
    static var text2: Color { dim(0xA3A3AB, increased: 0xCFCFD6) }
    /// Column headings, placeholders and zero amounts.
    static var text3: Color { dim(0x80808A, increased: 0xB4B4BE) }
    /// Amber: interaction, selection, focus and active states only. Expenses
    /// and errors have their own colors, so amber never means "bad".
    static let accent = Color(hex: 0xFF9A2E)
    /// Text and marks on the amber: white on it fails contrast.
    static let onAccent = Color(hex: 0x140A00)
    static let positive = Color(hex: 0x3ECF8E)
    /// Errors and negative balances. Deliberately not the accent.
    static let negative = Color(hex: 0xFF6B6B)
    /// Amber-yellow: a refused sync change. Used
    /// wherever the ledger needs a caution color instead of system orange.
    static let warning = Color(hex: 0xE8A33D)

    /// Chart series, validated for color-blind separation on `#111113`.
    static let chartIncome = Color(hex: 0x5A8CF0)
    static let chartExpense = Color(hex: 0xD6742A)
    static let chartSavings = Color(hex: 0x25A26C)
}

nonisolated extension Color {
    /// `0xFF5A3C` -> the color. Opaque; the palette has no alpha.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// Type scale. SF Pro with tabular figures, so columns of numbers line up
/// without per-column formatting tricks; the one monospaced face left is the
/// key cap. The sizes are the default text size's: every one is multiplied by
/// the size picked in Settings (`DisplaySettings`).
nonisolated enum Face {
    /// SF Pro at `size`, digits monospaced.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * Metrics.textScale, weight: weight).monospacedDigit()
    }

    /// Table rows and most body text.
    static var row: Font { ui(12) }
    /// Column headings and section titles: small, sentence case.
    static var label: Font { ui(11, .medium) }
    /// The status bar and the keyboard hints.
    static var footnote: Font { ui(11) }
    /// Captions under a figure, chart axes.
    static var small: Font { ui(10.5) }
    /// A KPI card's number.
    static var display: Font { ui(22, .semibold) }
    /// The savings figure in the summary panel.
    static var headline: Font { ui(24, .semibold) }
    /// Key caps: the only monospaced face.
    static var key: Font { .system(size: 10.5 * Metrics.textScale, design: .monospaced) }
}

/// Fixed metrics, so the grid, its header and the footer totals all agree on
/// column widths without a layout pass. The ones that hold text grow with it
/// (`scaled`); the paddings and the top bar, which has room to spare, do not.
nonisolated enum Metrics {
    /// The text size picked in Settings, 1 at the default one.
    static var textScale: CGFloat { DisplaySettings.shared.textSize.scale }

    /// A length that has to hold text, `length` at the default text size:
    /// a row's height, a column's width. Whole points, so hairlines stay
    /// sharp.
    static func scaled(_ length: CGFloat) -> CGFloat {
        (length * textScale).rounded()
    }

    static var rowHeight: CGFloat { scaled(24) }
    /// A table's column-heading row.
    static var headerHeight: CGFloat { scaled(26) }
    static let topBar: CGFloat = 44
    static var tabBar: CGFloat { scaled(27) }
    /// A text field or segmented control.
    static var control: CGFloat { scaled(26) }
    /// A pill button.
    static var pill: CGFloat { scaled(24) }
    /// Horizontal padding inside a table cell.
    static let cellPad: CGFloat = 8
    static let cardPad: CGFloat = 12
    static let cardRadius: CGFloat = 8
    static let gutter: CGFloat = 16
}

// MARK: - Shared chrome

/// A section heading: sentence case, `text3`.
struct SectionLabel: View {
    let text: String
    var tint: Color = Ink.text3

    var body: some View {
        Text(text)
            .font(Face.label)
            .foregroundStyle(tint)
    }
}

/// A rounded card with a hairline border. Every box in the mockups is one.
struct Panel<Content: View>: View {
    var padding: CGFloat = Metrics.cardPad
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.card, in: shape)
            .overlay(shape.strokeBorder(Ink.line, lineWidth: 1))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Metrics.cardRadius)
    }
}

/// A horizontal proportional bar, as under each category in the summary:
/// `tint` filling `fraction` of a `track` as wide as it is offered.
/// `rounded` draws both as capsules, as the category, fund and cap bars
/// are; a fixed length is a `.frame(width:)` around it.
struct MeterBar: View {
    /// 0...1; values outside are clamped.
    let fraction: Double
    var tint: Color = Ink.chartExpense
    var track: Color = Ink.line
    var height: CGFloat = 3
    var rounded = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                piece(track)
                piece(tint)
                    .frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }

    @ViewBuilder
    private func piece(_ color: Color) -> some View {
        if rounded {
            Capsule().fill(color)
        } else {
            Rectangle().fill(color)
        }
    }
}

/// A single hairline in the palette's line color. `Divider()` picks up the
/// system separator, which is too bright on this ground.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Ink.line).frame(height: 1)
    }
}
