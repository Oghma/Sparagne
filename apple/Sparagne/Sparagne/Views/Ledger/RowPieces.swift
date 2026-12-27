import SwiftUI
import SparagneCore

/// The DATA column's `01 gio`: the day in the row's size, the weekday smaller
/// and fainter, so the column scans by number (`.dy`).
struct DayLabel: View {
    let date: Date
    var tint: Color = Ink.text
    var struck = false

    var body: some View {
        HStack(spacing: 4) {
            Text(LedgerDate.dayNumber(date))
                .font(Face.row)
                .foregroundStyle(tint)
            Text(LedgerDate.weekday(date))
                .font(Face.small)
                .foregroundStyle(Ink.text3)
        }
        .strikethrough(struck)
        .lineLimit(1)
    }
}

/// A small label after a description (`.tag`): "rimborso", "da confermare".
/// `opacity` is the tint's strength in the ground behind the text.
struct RowTag: View {
    let text: String
    let tint: Color
    var opacity = 0.12

    var body: some View {
        Text(text)
            .font(Face.ui(10, .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: Metrics.scaled(16))
            .background(tint.opacity(opacity), in: RoundedRectangle(cornerRadius: 4))
            // Its whole width before the text beside it gets any, and "…"
            // only once that text is gone: in a narrow cell it shortens
            // rather than spilling into the next column.
            .layoutPriority(1)
    }
}

/// The 18-point buttons inside a row (`.btn.sm`): a ghost for the quiet
/// choice, an accent outline for the one that writes.
struct RowButtonStyle: ButtonStyle {
    enum Tone { case ghost, accent, neutral }

    var tone: Tone = .neutral

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .rowButtonChrome(tone)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension View {
    /// `RowButtonStyle`'s look, for a menu drawn as one of its buttons: a
    /// plain menu (`plainMenu`) draws only its label, so the label carries it.
    func rowButtonChrome(_ tone: RowButtonStyle.Tone = .neutral) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        let border: Color = switch tone {
        case .ghost: .clear
        case .accent: Ink.accent.opacity(0.4)
        case .neutral: Ink.line2
        }
        return font(Face.label)
            .foregroundStyle(tone == .accent ? Ink.accent : Ink.text2)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(height: Metrics.scaled(18))
            .background(tone == .ghost ? Color.clear : Ink.card, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
    }
}

/// The trash icon at the end of the row under the pointer, the way the
/// SETUP tables show their archive icon (`SetupIconButton`): one click
/// deletes the row with the undo toast, as its context menu does. Quiet in
/// `text3` until the pointer is on the icon itself, then red, the color of
/// what cannot be taken back once the toast is gone.
///
/// VoiceOver never reaches it inside a closed row, which it reads as one
/// sentence: the row's own Delete action is the way there.
struct RowDeleteButton: View {
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovering ? Ink.negative : Ink.text3)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .explained(String(localized: "Deletes the row, with a few seconds to undo; \u{2318}\u{232B} deletes the one of the selected cell"))
        .accessibilityLabel(String(localized: "Delete Transaction"))
    }
}

extension View {
    /// The cell being typed into (`.fbox`): a 20-point box on the raised
    /// ground with a 1.5-point accent ring inside, reaching 5 points into the
    /// cell's padding so the text does not move when the ring appears.
    func cellFocusRing(_ active: Bool) -> some View {
        padding(.horizontal, 5)
            .frame(height: Metrics.scaled(20))
            .background {
                if active { RoundedRectangle(cornerRadius: 4).fill(Ink.raised) }
            }
            .overlay {
                if active { RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.accent, lineWidth: 1.5) }
            }
            .padding(.horizontal, -5)
    }

    /// The selected cell, the cursor, while it is not being typed into: the
    /// same ring in the same box, on the line's own ground, so the raised
    /// fill is what says the caret is in it.
    func cellSelectionRing(_ active: Bool) -> some View {
        padding(.horizontal, 5)
            .frame(height: Metrics.scaled(20))
            .overlay {
                if active { RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.accent, lineWidth: 1.5) }
            }
            .padding(.horizontal, -5)
    }

    /// A tooltip only where there is something to say: most cells of a
    /// column have none, and should not raise an empty one.
    @ViewBuilder
    func help(ifAny text: String?) -> some View {
        if let text { help(text) } else { self }
    }

    /// The hairline under every line of the grid, inside its 24 points so the
    /// rows keep the pitch the empty lines below them are drawn at.
    func rowRule() -> some View {
        overlay(alignment: .bottom) {
            Rectangle().fill(Ink.rowLine).frame(height: 1)
        }
    }
}

/// Below the last line, the sheet goes on as empty ruled lines, as a
/// spreadsheet does (`.fill`): the grid reads as a sheet, not as a list
/// that ran out.
struct EmptyRowLines: View {
    var body: some View {
        // Read here rather than while drawing, so the lines follow the text
        // size.
        let pitch = Metrics.rowHeight
        Canvas { context, size in
            var y = pitch - 1
            while y < size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Ink.rowLine))
                y += pitch
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
