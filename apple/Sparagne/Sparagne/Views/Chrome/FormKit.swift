import SwiftUI
import SparagneCore

// The pieces every form of the app is drawn with: the
// Ricorrenze inspector, the modal sheets and the Settings window. One
// implementation, so a field in a sheet and a field in the inspector are the
// same box and change together; only the density differs (`FormMetrics`).
//
// Drawn by hand like the rest of the window: the system's grouped form,
// text field, switch and pop-up button are light-on-dark strangers on this
// ground.

/// How dense a form is. The inspector packs a column beside a table; a sheet
/// is a dialog of its own and gets room to breathe. Read from the
/// environment, so a form says it once (`FormSheet` does) instead of on
/// every row.
nonisolated struct FormMetrics: Equatable, Sendable {
    // As designed, at the default text size: a font takes the size picked in
    // Settings in `Face.ui`, the two lengths where they are read, below.
    private let label: CGFloat
    private let control: CGFloat
    /// The labels and what is typed.
    var fontSize: CGFloat
    /// Between the rows of a `FormGroup`.
    var rowSpacing: CGFloat
    /// An accent outline on the field being typed in. A sheet has nothing
    /// else to show where the cursor is; the inspector draws the amount, its
    /// one hero field, with the accent already, and keeps the rest quiet.
    var showsFocus: Bool

    /// The Ricorrenze inspector, and the default.
    static let inspector = FormMetrics(label: 80, control: 24, fontSize: 12, rowSpacing: 5, showsFocus: false)
    /// A sheet and the Settings window.
    static let sheet = FormMetrics(label: 132, control: 28, fontSize: 13, rowSpacing: 6, showsFocus: true)

    /// The label column on the left of a `FormRow`.
    var labelWidth: CGFloat { Metrics.scaled(label) }
    /// A `FormBox`'s height.
    var controlHeight: CGFloat { Metrics.scaled(control) }
}

extension EnvironmentValues {
    @Entry var formMetrics: FormMetrics = .inspector
}

// MARK: - Groups and rows

/// `DOVE`, `QUANDO`: a group's heading in small capitals, in `text3`.
struct FormGroupLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Face.ui(10.5, .semibold))
            .tracking(0.5)
            .textCase(.uppercase)
            .foregroundStyle(Ink.text3)
            .padding(.bottom, 1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A group of rows under an optional `FormGroupLabel`, as close together as
/// the form's density says.
struct FormGroup<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    @Environment(\.formMetrics) private var metrics

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            if let title {
                FormGroupLabel(title)
            }
            content
        }
    }
}

/// A labelled row: the label in the form's label column, in `text2`, the
/// control after it. Centered on a one-line control; on the first line of
/// one that wraps.
///
/// The label is hidden from VoiceOver: the control carries the same words as
/// its own label, and reading both would say them twice. A row whose value
/// is plain text is a `FormValueRow`.
///
/// `help` is a rule of the field its label does not say, on hover anywhere on
/// the row; a control with a tooltip of its own keeps it. Always there or
/// never for one row: a tooltip that came and went would take the caret.
struct FormRow<Content: View>: View {
    let label: String
    var alignment: VerticalAlignment = .center
    var help: String?
    @ViewBuilder var content: Content

    @Environment(\.formMetrics) private var metrics

    init(
        _ label: String,
        alignment: VerticalAlignment = .center,
        help: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.label = label
        self.alignment = alignment
        self.help = help
        self.content = content()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 8) {
            Text(label)
                .font(Face.ui(metrics.fontSize))
                .foregroundStyle(Ink.text2)
                .frame(width: metrics.labelWidth, alignment: .leading)
                .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: metrics.controlHeight + 2)
        .contentShape(Rectangle())
        .help(ifAny: help)
    }
}

/// A fact in a form: the label, and its value as text. Read as one element,
/// "label, value", where `FormRow` leaves the label to the control.
struct FormValueRow: View {
    let label: String
    let value: String

    @Environment(\.formMetrics) private var metrics

    init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(Ink.text2)
                .frame(width: metrics.labelWidth, alignment: .leading)
            Text(value)
                .foregroundStyle(Ink.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .font(Face.ui(metrics.fontSize))
        .frame(minHeight: metrics.controlHeight + 2)
        .accessibilityElement(children: .combine)
    }
}

/// A line under a field, in the control column: a rule the field has to
/// meet, a warning that never blocks, or why something failed with the
/// server's own words as the detail. `indented: false` spans the whole form,
/// for a paragraph about a group rather than a field.
struct FormNote: View {
    enum Tone { case plain, warning, negative }

    let text: String
    var tone: Tone = .plain
    var detail: String?
    var indented = true

    @Environment(\.formMetrics) private var metrics

    init(_ text: String, tone: Tone = .plain, detail: String? = nil, indented: Bool = true) {
        self.text = text
        self.tone = tone
        self.detail = detail
        self.indented = indented
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if tone == .warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: (metrics.fontSize - 2) * Metrics.textScale))
                    .foregroundStyle(Ink.warning)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .font(Face.ui(metrics.fontSize - 1))
                    .foregroundStyle(tone == .negative ? Ink.negative : Ink.text2)
                if let detail {
                    Text(detail)
                        .font(Face.ui(metrics.fontSize - 2))
                        .foregroundStyle(Ink.text3)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, indented ? metrics.labelWidth + 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Controls

/// The input box (`.inp` of the canvas): a `line2` border on the card
/// ground, as tall as the form's density says.
struct FormBox<Content: View>: View {
    /// Outlined in the accent: the field being typed in.
    var focused = false
    @ViewBuilder var content: Content

    @Environment(\.formMetrics) private var metrics

    var body: some View {
        HStack(spacing: 8) { content }
            .font(Face.ui(metrics.fontSize))
            .foregroundStyle(Ink.text)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: metrics.controlHeight, maxHeight: metrics.controlHeight, alignment: .leading)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Ink.accent : Ink.line2, lineWidth: 1))
    }
}

/// A one-line text field inside a `FormBox`. `prompt` is the grey text of an
/// empty field, for a field with no label column beside it or a format to
/// follow; `secure` hides what is typed.
struct FormTextField: View {
    let label: String
    @Binding var text: String
    var prompt: String?
    var secure = false

    @FocusState private var focused: Bool
    @Environment(\.formMetrics) private var metrics

    var body: some View {
        FormBox(focused: metrics.showsFocus && focused) {
            // An empty prompt rather than none: without one, the plain style
            // writes the label into the empty field, beside the label column
            // that already says it. Grey on its own: the box's text color
            // would otherwise make it look typed.
            let promptText = Text(verbatim: prompt ?? "").foregroundStyle(Ink.text3)
            Group {
                if secure {
                    SecureField(label, text: $text, prompt: promptText)
                } else {
                    TextField(label, text: $text, prompt: promptText)
                }
            }
            .textFieldStyle(.plain)
            .labelsHidden()
            .focused($focused)
            .accessibilityLabel(label)
        }
    }
}

/// A menu drawn as a `FormBox`, the chevron at its end. The items are any
/// buttons; `FormPicker` is the one-of-many case.
struct FormMenu<Items: View>: View {
    let label: String
    let value: String
    /// Outlined in the accent: the menu the keyboard is on.
    var focused = false
    @ViewBuilder var items: Items

    var body: some View {
        Menu {
            items
        } label: {
            FormBox(focused: focused) {
                Text(value).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Ink.text3)
            }
            .contentShape(Rectangle())
        }
        .plainMenu()
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

/// One of `options`, as a `FormMenu` whose items carry the system's
/// checkmark on the chosen one. Not `boxed`, it is a table cell's: its
/// `value` (the chosen item's title unless given) in `tint` with a small
/// chevron after it, so it reads as the other cells and still says it opens.
struct FormPicker<Option: Hashable>: View {
    let label: String
    @Binding var selection: Option
    let options: [Option]
    let title: (Option) -> String
    var boxed = true
    var value: String?
    var tint: Color = Ink.text

    var body: some View {
        let shown = value ?? title(selection)
        if boxed {
            FormMenu(label: label, value: shown) { picker }
        } else {
            Menu {
                picker
            } label: {
                HStack(spacing: 3) {
                    Text(verbatim: shown)
                        .foregroundStyle(tint)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(Ink.text3)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .plainMenu()
            .accessibilityLabel(label)
            .accessibilityValue(shown)
        }
    }

    private var picker: some View {
        Picker(label, selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(option)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// The canvas's 24 × 14 switch: amber with a dark knob when on, a grey
/// track when off. VoiceOver reads it as a toggle, with its state.
struct FormSwitch: View {
    let label: String
    let isOn: Bool
    /// What switching it does, on hover. None by itself: the label is
    /// already on screen, and as a tooltip it would hide the row's.
    var help: String?
    let set: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            set(!isOn)
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Ink.accent : Ink.line2)
                Circle()
                    .fill(isOn ? Ink.onAccent : Ink.text3)
                    .frame(width: 10, height: 10)
                    .padding(2)
            }
            .frame(width: 24, height: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .help(ifAny: help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint(help ?? "")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? String(localized: "Enabled") : String(localized: "Disabled"))
        .accessibilityAction { set(!isOn) }
    }
}

// MARK: - Where the money goes

/// The Wallet row of a form: a wallet, or "Any wallet" (`nil`) while the
/// vault offers it (`RecurringDraft.offersAnyWallet`), off when `mayClear`
/// says the form cannot go back to it.
struct WalletMenuRow: View {
    let store: AppStore
    @Binding var walletId: Uuid?
    /// The menu's width as designed; `nil` fills the row.
    var width: CGFloat?
    var mayClear: () -> Bool = { true }

    var body: some View {
        FormRow(String(localized: "Wallet")) {
            FormMenu(
                label: String(localized: "Wallet"),
                value: walletId.map { store.names.wallet($0) ?? TransactionRow.placeholder }
                    ?? String(localized: "Any wallet")
            ) {
                if RecurringDraft.offersAnyWallet(wallets: store.wallets.count) {
                    Button(String(localized: "Any wallet")) { walletId = nil }
                        .disabled(!mayClear())
                    Divider()
                }
                ForEach(store.wallets, id: \.id) { wallet in
                    Button(wallet.name) { walletId = wallet.id }
                }
            }
            .frame(width: width.map { Metrics.scaled($0) })
        }
    }
}

/// The Flow row of a form: a flow, or Unallocated (`nil`), off when
/// `mayClear` says the form cannot go back to it.
struct FlowMenuRow: View {
    let store: AppStore
    @Binding var flowId: Uuid?
    /// The menu's width as designed; `nil` fills the row.
    var width: CGFloat?
    var mayClear: () -> Bool = { true }

    var body: some View {
        FormRow(String(localized: "Flow")) {
            FormMenu(
                label: String(localized: "Flow"),
                value: flowId.map { store.names.flow($0) ?? TransactionRow.placeholder } ?? NameBook.unallocatedLabel
            ) {
                Button(NameBook.unallocatedLabel) { flowId = nil }
                    .disabled(!mayClear())
                Divider()
                ForEach(store.flows.filter { !$0.isUnallocated }, id: \.id) { flow in
                    Button(flow.name) { flowId = flow.id }
                }
            }
            .frame(width: width.map { Metrics.scaled($0) })
        }
    }
}

/// One end of a transfer between wallets, "From" or "To": any wallet but
/// `other`, the one at the other end. None is not on offer: a transfer
/// names both.
struct TransferEndMenuRow: View {
    let label: String
    let store: AppStore
    @Binding var walletId: Uuid?
    let other: Uuid?

    var body: some View {
        FormRow(label) {
            FormMenu(label: label, value: walletId.flatMap { store.names.wallet($0) } ?? TransactionRow.placeholder) {
                ForEach(store.wallets.filter { $0.id != other }, id: \.id) { wallet in
                    Button(wallet.name) { walletId = wallet.id }
                }
            }
        }
    }
}

// MARK: - Sheets

/// A sheet of the window: its title at 15 semibold with an optional line in
/// `text2` under it, the content, and a footer band of buttons aligned right
/// (`FormCancelButton`, `FormPrimaryButton`, `FormDestructiveButton`). The
/// ground is the window's sheet color, so a dialog reads as part of the
/// terminal rather than the system's grouped form.
struct FormSheet<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String?
    var width: CGFloat = 440
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    init(
        _ title: String,
        subtitle: String? = nil,
        width: CGFloat = 440,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.subtitle = subtitle
        self.width = width
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Face.ui(15, .semibold))
                        .foregroundStyle(Ink.text)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(Face.ui(12.5))
                            .foregroundStyle(Ink.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                content
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                footer
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Ink.bg)
            .overlay(alignment: .top) { Hairline() }
        }
        .frame(width: Metrics.scaled(width))
        .background(Ink.sheet)
        .presentationBackground(Ink.sheet)
        .environment(\.formMetrics, .sheet)
    }
}

/// The line at the left of a sheet's footer, before its buttons: what is
/// missing or what saving does, in `text3`, or what is wrong, in `negative`.
/// It keeps its place without a note, so the buttons stay at the right.
struct FormFooterNote: View {
    let note: DraftNote?

    init(_ note: DraftNote?) {
        self.note = note
    }

    var body: some View {
        Text(note?.text ?? "")
            .font(Face.ui(11.5))
            .foregroundStyle(note?.isMistake == true ? Ink.negative : Ink.text3)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Cancel: a ghost button, and esc. `shortcut: false` leaves esc to a field
/// of the sheet that has a use for it, such as a list to close.
struct FormCancelButton: View {
    var title = String(localized: "Cancel")
    var shortcut = true
    let action: () -> Void

    var body: some View {
        Button(title, role: .cancel, action: action)
            .buttonStyle(.chrome(.ghost))
            .keyboardShortcut(shortcut ? .cancelAction : nil)
    }
}

/// The action the sheet is for: the accent, and ↩. `shortcut: false` leaves
/// ↩ to a field of the sheet that has a use for it, such as a list to pick
/// from.
struct FormPrimaryButton: View {
    let title: String
    var role: ButtonRole?
    var shortcut = true
    let action: () -> Void

    var body: some View {
        Button(title, role: role, action: action)
            .buttonStyle(.chrome(.primary))
            .keyboardShortcut(shortcut ? .defaultAction : nil)
    }
}

/// An action that loses something: its words in `negative`, on a bordered
/// button so it still reads as one. No ↩, so a stray return cannot trigger
/// it.
struct FormDestructiveButton: View {
    let title: String
    var small = false
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text(title).foregroundStyle(Ink.negative)
        }
        .buttonStyle(.chrome(small ? .ghost : .bordered, small: small))
    }
}
