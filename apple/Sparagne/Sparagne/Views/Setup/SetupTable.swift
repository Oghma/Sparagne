import SwiftUI
import SparagneCore

// The frame the Setup tables share: a card with a title row, a header, rows
// of 24 pt with a hairline under each, the pieces the rows are made of and
// the one rule of editing them. Their cells are the ledger's `GridCell`.

/// The width of the trailing column that holds the archive icon.
enum SetupColumn {
    static let action: CGFloat = 36
}

/// A rounded card with a title, an optional hint in `text3` and an optional
/// control at the right of the title.
struct SetupCard<Accessory: View, Content: View>: View {
    let title: String
    var hint: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(title: title, hint: hint, bottomPadding: 4) { accessory }
            content
        }
        .headedCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension SetupCard where Accessory == EmptyView {
    init(title: String, hint: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, hint: hint, accessory: { EmptyView() }, content: content)
    }
}

/// The rows of a card's table.
struct SetupTableBody<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        // Past the card's padding: the rows' own lines their text up with the
        // title, and a hovered row's background sits 4 pt from the border.
        VStack(spacing: 0) { content }
            .padding(.horizontal, -Metrics.cellPad)
    }
}

/// The column headings, in `text3` over a `line2` rule.
struct SetupHeaderRow<Content: View>: View {
    /// As the table's rows are inset.
    var horizontalPadding: CGFloat = 0
    /// One heading for VoiceOver, for a table whose card has none.
    var accessibilityHeader = false
    @ViewBuilder var content: Content

    var body: some View {
        let row = HStack(spacing: 0) { content }
            .font(Face.label)
            .foregroundStyle(Ink.text3)
            .padding(.horizontal, horizontalPadding)
            .frame(height: Metrics.headerHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(Ink.line2).frame(height: 1) }
        if accessibilityHeader {
            row
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
        } else {
            row
        }
    }
}

/// One row, 24 pt unless `height` says otherwise: raised and without its
/// hairline when `highlighted`, the amber bar when `editing`.
struct SetupRow<Content: View>: View {
    var highlighted = false
    var editing = false
    var separator = true
    /// A `line2` rule above the row, for the totals.
    var topRule = false
    var height: CGFloat = Metrics.rowHeight
    /// As the table's header is inset.
    var horizontalPadding: CGFloat = 0
    /// A row that runs to the edges of a card without padding: square, with
    /// the bar the whole height, and its hairline gone only while edited.
    var flush = false
    /// How far short of the row's ends the bar stops, unless `flush`.
    var barInset: CGFloat = 3
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .contentShape(Rectangle())
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: flush ? 0 : 4).fill(Ink.raised)
                }
            }
            .overlay(alignment: .bottom) {
                if separator && !(flush ? editing : highlighted) {
                    Rectangle().fill(Ink.rowLine).frame(height: 1)
                }
            }
            .overlay(alignment: .top) {
                if topRule { Rectangle().fill(Ink.line2).frame(height: 1) }
            }
            .overlay(alignment: .leading) {
                if editing {
                    RoundedRectangle(cornerRadius: flush ? 0 : 1)
                        .fill(Ink.accent)
                        .frame(width: 2)
                        .padding(.vertical, flush ? 0 : barInset)
                }
            }
    }
}

/// A small label in a `raised` pill, "system" or "archived"; not `fixed`, it shortens with "…".
struct SetupTag: View {
    let text: String
    var fixed = true

    var body: some View {
        Text(text)
            .font(Face.ui(10, .semibold))
            .foregroundStyle(Ink.text3)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: Metrics.scaled(16))
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 4))
            .fixedSize(horizontal: fixed, vertical: fixed)
    }
}

/// An alias as a chip.
struct AliasChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Face.footnote)
            .foregroundStyle(Ink.text2)
            .padding(.horizontal, 5)
            .frame(height: Metrics.scaled(16))
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }
}

/// The icon button of a row's last column. Only the row under the pointer
/// shows one, so a quiet table stays quiet.
struct SetupIconButton: View {
    let symbol: String
    let help: String
    let label: String
    /// Smaller and heavier for a glyph that reads as a mark (`xmark`) rather
    /// than a picture.
    var symbolSize: CGFloat = 11
    var symbolWeight: Font.Weight = .medium
    let action: () -> Void

    /// The tooltip again for VoiceOver, unless it only repeats the label.
    private var hint: String { help == label ? "" : help }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: symbolWeight))
                .foregroundStyle(Ink.text3)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }
}

/// The last column's archive or restore icon, `shown` on the row under the pointer of a vault that may change.
struct SetupArchiveCell: View {
    let name: String
    var archived = false
    let shown: Bool
    /// What archiving takes, for a table with a rule of its own.
    var archiveHelp = ControlHint.archive
    let action: () -> Void

    var body: some View {
        GridCell(width: SetupColumn.action) {
            // Always laid out: a cell with nothing in it loses its width, and
            // the row's columns would move when the icon appears.
            button
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .accessibilityHidden(!shown)
        }
    }

    @ViewBuilder
    private var button: some View {
        if archived {
            SetupIconButton(
                symbol: "tray.and.arrow.up",
                help: ControlHint.restoreArchived,
                label: String(localized: "Restore \(name)"),
                action: action
            )
        } else {
            SetupIconButton(
                symbol: "archivebox",
                help: archiveHelp,
                label: String(localized: "Archive \(name)"),
                action: action
            )
        }
    }
}

/// An archived row, its cells dimmed by the table: raised under the
/// pointer, with the restore icon there and Restore in its menu.
struct SetupArchivedRow<Cells: View>: View {
    let name: String
    let id: Uuid
    @Binding var hovered: Uuid?
    let canWrite: Bool
    let restore: () -> Void
    @ViewBuilder var cells: Cells

    var body: some View {
        SetupRow(highlighted: hovered == id) {
            cells
            SetupArchiveCell(name: name, archived: true, shown: hovered == id && canWrite, action: restore)
        }
        .hoverId($hovered, id)
        .contextMenu {
            if canWrite { Button(String(localized: "Restore"), action: restore) }
        }
    }
}

/// The last row of a table whose lines are made in a sheet, "New loan…":
/// a plus and its words, raised under the pointer.
struct SetupNewRow: View {
    let title: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .accessibilityHidden(true)
            Text(title)
        }
        .font(Face.row)
        .foregroundStyle(hovered ? Ink.text2 : Ink.text3)
        .padding(.horizontal, Metrics.cellPad)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(hovered ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 4))
        .newRowButton(title, action: action)
        .onHover { hovered = $0 }
    }
}

extension View {
    /// A "New…" row as a button: a click anywhere on it, and one stop for
    /// VoiceOver, whatever its cells show.
    func newRowButton(_ title: String, action: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    /// What VoiceOver offers on a row read as one element, which its icon and
    /// its menu cannot say: Edit while it is running, and Archive or Restore.
    /// None in a vault only read.
    func archivableRowActions(
        archived: Bool,
        canWrite: Bool,
        edit: @escaping () -> Void,
        toggleArchived: @escaping () -> Void
    ) -> some View {
        accessibilityActions {
            if canWrite {
                if !archived {
                    Button(String(localized: "Edit\u{2026}"), action: edit)
                }
                Button(archived ? String(localized: "Restore") : String(localized: "Archive"), action: toggleArchived)
            }
        }
    }
}

// MARK: - Editing by rows

/// A cell that can hold the caret in a table edited by rows: its row, `nil`
/// for the empty line.
protocol RowFocus: Hashable {
    var row: Uuid? { get }
}

/// What a table edited by rows keeps: the open row and its draft, and the
/// empty line's own draft, apart so the two never overwrite each other.
struct RowEditing<Draft> {
    /// The open row; `nil` when none is, the empty line included.
    var row: Uuid?
    var draft: Draft
    var newLine: Draft
    private let blank: Draft

    init(_ blank: Draft) {
        self.blank = blank
        draft = blank
        newLine = blank
    }

    /// The row open other than `id`. Opening `id` saves it first, and stops
    /// when it refuses: the click that would have left it does not lose
    /// what was typed.
    func other(than id: Uuid) -> Uuid? {
        row == id ? nil : row
    }

    /// `id` open on the draft `make` builds. The open row keeps its draft:
    /// another cell of it only moves the caret.
    mutating func open(_ id: Uuid, draft make: () -> Draft) {
        guard row != id else { return }
        row = id
        draft = make()
    }

    /// esc on the open row: it closes unsaved, and the caret goes.
    mutating func cancel<Focus>(_ focus: FocusState<Focus?>.Binding) {
        row = nil
        focus.wrappedValue = nil
    }

    mutating func clearNewLine() {
        newLine = blank
    }

    /// esc on the empty line: it empties, and the caret goes.
    mutating func cancelNewLine<Focus>(_ focus: FocusState<Focus?>.Binding) {
        newLine = blank
        focus.wrappedValue = nil
    }

    /// ↩ in whichever line holds the caret. The open row loses it once
    /// `commit` took the row; the empty line goes to `commitNewLine`.
    func submit<Focus: RowFocus>(
        _ focus: FocusState<Focus?>.Binding,
        commit: (Uuid) -> Bool,
        commitNewLine: () -> Void
    ) {
        if let row = focus.wrappedValue?.row {
            if commit(row) { focus.wrappedValue = nil }
        } else {
            commitNewLine()
        }
    }
}

/// A text cell of a Setup table.
nonisolated struct SetupFocus<Field: Hashable>: RowFocus {
    let row: Uuid?
    let field: Field
}

/// A text cell as the Setup tables type into it: plain, in the row's face,
/// ↩ for `submit`.
struct SetupTextField<Focus: Hashable>: View {
    let placeholder: String
    @Binding var text: String
    var alignment: TextAlignment = .leading
    let focus: FocusState<Focus?>.Binding
    let key: Focus
    let submit: () -> Void

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(Face.row)
            .multilineTextAlignment(alignment)
            .foregroundStyle(Ink.text)
            .focused(focus, equals: key)
            .onSubmit(submit)
    }
}

extension View {
    /// The one rule of the tables edited by rows: the open row is saved
    /// when the focus leaves it, for another cell or for nothing with the
    /// pointer elsewhere, the way a spreadsheet does. The row's own context
    /// menu resigns the field without giving the focus to anything, with the
    /// pointer over the row: that is not leaving it. Another vault drops the
    /// open row and empties the empty line; a vault turned read-only drops
    /// the open row, which could not be saved.
    ///
    /// Whoever drops the open row clears it before the focus, so the blur
    /// that follows is not read as leaving it.
    func editsRows<Focus: RowFocus, Draft>(
        _ rows: Binding<RowEditing<Draft>>,
        focus: FocusState<Focus?>.Binding,
        hovered: Uuid?,
        store: AppStore,
        commit: @escaping (Uuid) -> Void
    ) -> some View {
        onChange(of: store.currentVault?.id) { _, _ in
            rows.wrappedValue.row = nil
            focus.wrappedValue = nil
            rows.wrappedValue.clearNewLine()
        }
        .onChange(of: focus.wrappedValue) { old, new in
            guard let open = rows.wrappedValue.row else { return }
            if let new {
                if new.row != open { commit(open) }
            } else if old?.row == open, hovered != open {
                commit(open)
            }
        }
        .onChange(of: store.isReadOnly) { _, _ in
            rows.wrappedValue.row = nil
            focus.wrappedValue = nil
        }
    }

    /// esc while `active`, and otherwise left to whoever else wants it.
    func onEscape(when active: Bool = true, perform action: @escaping () -> Void) -> some View {
        onKeyPress(.escape) {
            guard active else { return .ignored }
            action()
            return .handled
        }
    }
}

/// The 72 × 2 pt bar itself.
struct CapBar: View {
    let fraction: Double

    var body: some View {
        MeterBar(fraction: fraction, tint: Ink.chartIncome, track: Ink.line2, height: 2, rounded: true)
            .frame(width: Metrics.scaled(72))
            .accessibilityElement()
            .accessibilityLabel(String(localized: "\(fraction.formatted(.percent.precision(.fractionLength(0)))) of the cap"))
    }
}
