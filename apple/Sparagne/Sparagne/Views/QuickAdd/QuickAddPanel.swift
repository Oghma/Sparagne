import SwiftUI
import SparagneCore

/// ⌘K: the one-line quick-add grammar, floating near the top of the window,
/// and the command palette when the line starts with `>` or ⇧⌘P opened it.
///
/// The grid covers the common case; this covers the fast case, where the
/// whole row is one line of text and the fingers never leave the keyboard.
/// One field, two grammars: a transaction, or a command. Under the field are
/// the kind and the fields of the line (`QuickAddLine`, `QuickAddVault`), as
/// controls: each says what the line has for it, or what will be written
/// without, and writes its symbol in the line when one is picked, so nobody
/// has to know the grammar and whoever uses it sees how it is read before ↩.
/// Opened with ⇧⌘P, or on a vault that is only read, the field is the
/// palette alone (`commandsOnly`).
struct QuickAddOverlay: View {
    @Bindable var store: AppStore
    let engine: SyncEngine?
    /// Opened with ⇧⌘P: the palette from the start, with no `>` to type.
    let asPalette: Bool
    @Binding var isPresented: Bool

    @Environment(WindowCommands.self) private var commands
    @FocusState private var focused: Bool
    @State private var palette = CommandPaletteModel()
    /// What the vault's history files the line's note under, when the line
    /// names no category: shown beside the chips, added only by ⇥.
    @State private var hint: NoteSuggestion?
    /// Whether the `?` beside the field is on: the grammar shows under the line.
    private let preferences = AppPreferences.shared
    /// «Another day…» was picked: the calendar is open.
    @State private var picksDay = false

    static var width: CGFloat { Metrics.scaled(600) }

    /// The panel is the palette and nothing else: the list shows from the
    /// start, whatever is typed filters it, and the `>` may be typed or not.
    /// Always so for an account that only reads the vault, which has no row
    /// to add.
    private var commandsOnly: Bool { asPalette || !store.canWrite }

    /// `>` in first position turns the field into the palette.
    private var isCommand: Bool { commandsOnly || CommandPaletteModel.isCommand(store.quickAddText) }

    /// What filters the palette: the text after the `>`, or the whole line
    /// when the panel is only the palette and no `>` was typed.
    private var query: String {
        let text = store.quickAddText
        guard commandsOnly, !CommandPaletteModel.isCommand(text) else { return CommandPaletteModel.query(in: text) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            input
            if isCommand {
                Hairline()
                CommandPaletteList(model: palette, onRun: close)
            } else {
                Hairline()
                VStack(alignment: .leading, spacing: 10) {
                    kinds
                    fields
                    reading
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            if preferences.showsQuickAddGuide, !isCommand {
                Hairline()
                // Scrolls where the window is too short for it.
                ViewThatFits(in: .vertical) {
                    guide
                    ScrollView { guide }
                }
            }
            footer
        }
        .frame(width: Self.width, alignment: .leading)
        .background(Ink.float)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Ink.line2, lineWidth: 1))
        .shadow(color: .black.opacity(0.65), radius: 30, y: 24)
        .onAppear {
            focused = true
            refreshActions()
        }
        // The entries say what the toggles will do and list the other vaults,
        // so they are built fresh every time the `>` is typed.
        .onChange(of: isCommand) { _, now in
            if now { refreshActions() }
        }
        .onChange(of: store.quickAddText) { _, _ in
            palette.query = query
        }
        .task(id: store.quickAddText) { await suggestCategory() }
        .onExitCommand(perform: close)
        // `resolveAmbiguous` resubmits from the error alert's candidate
        // buttons, outside this field's own `onSubmit`, and clears the line
        // when it saves it. Only that closes the panel (`QuickAddSave`): a
        // pending void flushing saves too, and must not close a panel that is
        // still empty or take away a line being typed.
        .onChange(of: QuickAddSave(savedAt: store.savedAt, line: store.quickAddText)) { old, new in
            if new.savedLine(after: old) { isPresented = false }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14) }

    private var trimmed: String {
        store.quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - The field

    private var input: some View {
        HStack(spacing: 10) {
            // A plus would promise a row the panel cannot add.
            Image(systemName: commandsOnly ? "chevron.right" : "plus")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Ink.accent)
                .accessibilityHidden(true)
            TextField(
                "",
                text: $store.quickAddText,
                prompt: Text(placeholder).foregroundStyle(Ink.text3)
            )
            .textFieldStyle(.plain)
            .font(Face.ui(16))
            .foregroundStyle(Ink.text)
            .focused($focused)
            .accessibilityLabel(commandsOnly ? String(localized: "Command Palette") : String(localized: "Quick Add"))
            // The arrows belong to the list while the field is a palette, and
            // to the kind of the line when it is not: one line has nowhere
            // else to go up or down.
            .onKeyPress(.upArrow) { move(by: -1) }
            .onKeyPress(.downArrow) { move(by: 1) }
            // ⇥ takes the hint into the line, where the chips show it; without
            // one the key does what it always did.
            .onKeyPress(.tab) {
                guard !isCommand, let categoryHint else { return .ignored }
                store.quickAddText = line.setting(.category, to: QuickAddLine.categoryWord(for: categoryHint))
                return .handled
            }
            .onSubmit(submit)
            if !isCommand { guideButton }
        }
        .padding(.horizontal, 16)
        .frame(height: Metrics.scaled(52))
    }

    /// Shows and hides the grammar; the field keeps the caret.
    private var guideButton: some View {
        Button {
            preferences.showsQuickAddGuide.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 14))
                .foregroundStyle(preferences.showsQuickAddGuide ? Ink.accent : Ink.text3)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "How to write a line: every symbol, with an example"))
        .accessibilityLabel(String(localized: "How to write a line"))
        .accessibilityHint(String(localized: "How to write a line: every symbol, with an example"))
        .accessibilityAddTraits(preferences.showsQuickAddGuide ? .isSelected : [])
    }

    private var guide: some View {
        QuickAddGuideList()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
    }

    /// The grammar in words, or what the palette takes.
    private var placeholder: String {
        commandsOnly
            ? String(localized: "Type a command")
            : String(localized: "amount description #category @wallet >flow")
    }

    private func move(by step: Int) -> KeyPress.Result {
        if isCommand {
            palette.list.move(by: step)
        } else {
            store.quickAddText = line.setting(line.kind.moved(by: step))
        }
        return .handled
    }

    private func submit() {
        if isCommand {
            // Nothing highlighted means nothing matched: stay open so the
            // query can be fixed.
            Task { if await palette.run() { close() } }
            return
        }
        Task {
            // A refused line stays, with the alert up, so the user can fix it
            // instead of closing over an empty grid; a blank one has nothing
            // to fix.
            if await store.submit(quickAdd: store.quickAddText) || trimmed.isEmpty {
                isPresented = false
            }
        }
    }

    // MARK: - The line's controls

    private var line: QuickAddLine { QuickAddLine(store.quickAddText) }

    /// The line's kind, which picking another one writes before the amount.
    private var kinds: some View {
        SegmentedStrip(
            options: QuickAddLine.Kind.allCases,
            selection: Binding(
                get: { line.kind },
                set: { store.quickAddText = line.setting($0) }
            ),
            label: { $0.title },
            name: String(localized: "Kind"),
            tip: { $0.help }
        )
    }

    /// Category, wallet, flow, person and day, or the ends of a transfer.
    private var fields: some View {
        let line = self.line
        let today = CoreDate.day(Date())
        return FlowLayout(spacing: 6) {
            ForEach(QuickAddVault(store).fields(of: line, today: today)) { field in
                // The amount comes first on the line, and the first end of a
                // transfer before the second: picked earlier, a field would
                // take its place.
                let waits = !line.hasAmount || field.field == .to && line.value(of: .from) == nil
                FieldMenu(
                    field: field,
                    pick: { store.quickAddText = self.line.setting(field.field, to: $0) },
                    pickDay: { picksDay = true }
                )
                .disabled(waits)
                .help(waits && !line.hasAmount ? String(localized: "First type the amount") : field.help)
                .popover(isPresented: field.field == .date ? $picksDay : .constant(false), arrowEdge: .bottom) {
                    calendar(today: today)
                }
            }
        }
    }

    /// Any day, for the ones the menu does not list.
    private func calendar(today: NaiveDate) -> some View {
        DatePicker(
            String(localized: "Day"),
            selection: Binding(
                get: {
                    let day = line.value(of: .date).flatMap { QuickAddVault.date($0, today: today) }
                    return CoreDate.localDay(day ?? today) ?? Date()
                },
                set: { new in
                    let word = QuickAddLine.dateWord(for: CoreDate.day(new), today: today)
                    store.quickAddText = line.setting(.date, to: word)
                    picksDay = false
                }
            ),
            displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .labelsHidden()
        .padding(10)
    }

    /// The amount and the description as they were read and what the line
    /// still wants, or what is wrong with it in red and how to write it. The
    /// parser's own words are the tooltip.
    @ViewBuilder
    private var reading: some View {
        let result = store.preview(quickAdd: trimmed)
        let expected = QuickAddExpectation.next(
            in: line,
            reading: result,
            needsWallet: QuickAddVault(store).wallet == nil
        )
        switch result {
        case .success(let parsed):
            let read = QuickAddReading(parsed, currency: store.currency)
            FlowLayout(spacing: 6) {
                ReadChip(
                    label: String(localized: "amount"),
                    value: read.amount,
                    tip: String(localized: "The amount as Sparagne reads it")
                )
                ReadChip(
                    label: String(localized: "description"),
                    value: read.description ?? String(localized: "quickAdd.noDescription", defaultValue: "none"),
                    isDefault: read.description == nil,
                    tip: String(localized: "Whatever on the line is not another field")
                )
                if let category = categoryHint {
                    HintChip(category: category)
                }
            }
            .accessibilityElement(children: .combine)
            if let expected { ExpectationLine(expected: expected) }
        case .failure(let error):
            if let expected {
                ExpectationLine(expected: expected)
                if trimmed.isEmpty {
                    Text(String(localized: "For example: -12.50 pizza #food @cash >groceries. The ? lists every symbol."))
                        .font(Face.row)
                        .foregroundStyle(Ink.text3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                failure(error)
            }
        }
    }

    private func failure(_ error: QuickAddError) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(ErrorMessages.summary(for: error.code))
                .foregroundStyle(Ink.negative)
            if let recovery = ErrorMessages.recovery(for: error) {
                Text(recovery)
                    .foregroundStyle(Ink.text2)
            }
        }
        .font(Face.row)
        .fixedSize(horizontal: false, vertical: true)
        .help(error.message)
        .accessibilityElement(children: .combine)
    }

    // MARK: - The footer

    /// The keys the panel takes, for the mode it is in.
    private var footer: some View {
        HStack(spacing: 16) {
            if isCommand {
                hint("\u{2191}\u{2193}", String(localized: "select"))
                hint("\u{21A9}", String(localized: "run"))
            } else {
                hint("\u{21A9}", String(localized: "add"))
                hint("\u{2191}\u{2193}", String(localized: "kind"))
                hint("\u{21E5}", String(localized: "suggested category"))
                hint(">", String(localized: "commands"))
            }
            hint("esc", String(localized: "close"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.bg)
        .overlay(alignment: .top) { Hairline() }
        .accessibilityElement(children: .combine)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        KeyHint(key: key, label: label, font: Face.ui(11.5))
    }

    // MARK: - Actions

    private func close() {
        store.quickAddText = ""
        isPresented = false
    }

    private func refreshActions() {
        palette.actions = CommandPaletteModel.ledgerActions(store: store, engine: engine, commands: commands)
        palette.query = query
    }

    /// The note of the line as typed, when the line parses and names no
    /// category.
    private var noteWithoutCategory: String? {
        guard !trimmed.isEmpty, !isCommand, case .success(let parsed) = store.preview(quickAdd: trimmed) else {
            return nil
        }
        return QuickAddSummary.noteWithoutCategory(parsed)
    }

    /// The hint, while it is about the note on the line.
    private var categoryHint: String? {
        guard let hint, hint.note == noteWithoutCategory else { return nil }
        return hint.category
    }

    /// The line has been still for a moment: ask the core about its note. An
    /// answer for a note the line no longer has is dropped.
    private func suggestCategory() async {
        guard let note = noteWithoutCategory, hint?.note != note else { return }
        guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
        guard let category = await store.suggestedCategory(forNote: note), noteWithoutCategory == note else { return }
        hint = NoteSuggestion(note: note, category: category)
    }
}

/// The store's last save and the panel's line, watched together: the panel
/// closes when a save took its line, and on no other save.
///
/// `AppStore.submit(quickAdd:)` stamps `savedAt` and empties the line in one
/// stretch on the main actor, so both changes reach the view in the same
/// update. Every other save, a pending void flushing say, leaves the line as
/// it was, empty or not.
struct QuickAddSave: Equatable {
    let savedAt: Date?
    let line: String

    /// Whether this state, coming after `old`, is the panel's line saved: a
    /// new save, and the line that was there gone with it.
    func savedLine(after old: QuickAddSave) -> Bool {
        savedAt != old.savedAt && line.isEmpty && !old.line.isEmpty
    }
}

// MARK: - Controls and chips

/// One field of the line as a menu: its name, what the line has for it or
/// what will be written without (in `text3`), and the vault's own values.
private struct FieldMenu: View {
    let field: QuickAddField
    /// The word to write for the field; `nil` takes it off the line.
    let pick: (String?) -> Void
    /// Opens the calendar.
    let pickDay: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            ForEach(field.choices) { choice in
                // A toggle for the menu's own checkmark.
                Toggle(choice.label, isOn: Binding(
                    get: { field.state == .said && choice.label == field.value },
                    set: { _ in if let word = choice.word { pick(word) } }
                ))
                .disabled(choice.word == nil)
            }
            if field.field == .date {
                Button(String(localized: "Another day\u{2026}"), action: pickDay)
            }
            if field.state == .said {
                Divider()
                Button(String(localized: "Take It off the Line")) { pick(nil) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(field.title).foregroundStyle(Ink.text3)
                Text(field.value)
                    .foregroundStyle(valueColor)
                    .frame(maxWidth: Metrics.scaled(180))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Ink.text3)
            }
            .font(Face.row)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: Metrics.scaled(24))
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .plainMenu()
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel(field.title)
        .accessibilityValue(field.value)
        .accessibilityHint(field.help)
    }

    private var valueColor: Color {
        switch field.state {
        case .said: Ink.text
        case .fallback: Ink.text3
        case .missing: Ink.accent
        }
    }
}

/// A part of the line no control shows: the small word naming it, then its
/// value.
private struct ReadChip: View {
    let label: String
    let value: String
    var isDefault = false
    let tip: String

    var body: some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Ink.text3)
            Text(value)
                .foregroundStyle(isDefault ? Ink.text3 : Ink.text)
                .frame(maxWidth: Metrics.scaled(320))
        }
        .font(Face.row)
        .lineLimit(1)
        .frame(height: Metrics.scaled(24))
        .padding(.trailing, 8)
        .help(tip)
    }
}

/// What the line still wants, in words.
private struct ExpectationLine: View {
    let expected: QuickAddExpectation

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
            Text(expected.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Face.row)
        .foregroundStyle(Ink.accent)
        .accessibilityElement(children: .combine)
    }
}

/// The category the history suggests for the note, offered with ⇥: in the
/// accent, since it is the one thing on the panel waiting for a key.
private struct HintChip: View {
    let category: String

    var body: some View {
        HStack(spacing: 6) {
            KeyCap(text: "\u{21E5}")
            Text(category).foregroundStyle(Ink.accent)
        }
        .font(Face.row)
        .lineLimit(1)
        .padding(.leading, 4)
        .padding(.trailing, 9)
        .frame(height: Metrics.scaled(24))
        .background(Ink.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        .help(String(localized: "The category of your last entries like this one; Tab adds it"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Suggested category \(category), tab to add it"))
    }
}

