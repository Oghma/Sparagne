import SwiftUI
import SparagneCore
import UniformTypeIdentifiers

/// Importing a bank or card statement (`core/src/statement/mod.rs`), in one
/// sheet with four pages: choose the file, map its columns and pick where
/// it goes, review every row, read the report.
///
/// The model (`StatementImportModel`) holds the choices and talks to the
/// core; this view only lays the pages out, in the frame every dialog of the
/// window shares (`FormSheet`): the title, the steps, the page, and the
/// buttons in the footer band. Problems show on the sheet itself, under the
/// page: the window's alert would wait until the sheet is gone.
struct StatementImportSheet: View {
    let store: AppStore
    /// The file the sheet was opened for, dropped on the window; `nil` to
    /// choose one here.
    private let file: URL?
    @State private var model: StatementImportModel
    @State private var choosingFile = false
    /// Import was pressed with an advised wallet not ticked: the sheet asks
    /// first, as importing again cannot undo it.
    @State private var confirmingUnticked = false
    /// The list under the CATEGORY field being typed into, the review's
    /// (`StatementReview`) or a description rule's (`StatementMappingEditor`).
    /// Held here because the footer's ↩ and esc are the list's while it is
    /// open.
    @State private var completion = CategoryCompletionModel()
    @Environment(\.dismiss) private var dismiss

    /// What the file panel offers: CSV, TSV and plain text, which is what
    /// banks call their exports.
    private static let fileTypes: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText, .text]

    /// Wider and taller than the other sheets: the review has nine columns,
    /// ten for an export holding several accounts, an editable note among
    /// them. It hangs over the sides of a compact window (`WindowWidth`).
    private static let size = CGSize(width: 1140, height: 640)

    /// `engine` syncs the vault before a file is planned and before it is
    /// imported (`StatementImportModel.syncRound`); `nil` for a database that
    /// never syncs.
    init(store: AppStore, engine: SyncEngine? = nil, file: URL? = nil) {
        self.store = store
        self.file = file
        _model = State(initialValue: StatementImportModel(
            store: store,
            sync: engine.map { StatementImportModel.syncRound(on: $0) }
        ))
    }

    var body: some View {
        FormSheet(String(localized: "Import Statement"), width: Self.size.width) {
            VStack(alignment: .leading, spacing: 14) {
                StepStrip(model: model)
                Group {
                    if store.isReadOnly {
                        readOnly
                    } else {
                        page
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                status
            }
        } footer: {
            buttons
        }
        .frame(height: Metrics.scaled(Self.size.height))
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: Self.fileTypes) { result in
            switch result {
            case .success(let url): Task { await model.open(url) }
            case .failure(let error): model.problem = StatementImportProblem(error)
            }
        }
        .modifier(StatementDrop(isEnabled: takesDrop) { url in Task { await model.open(url) } })
        .task {
            if let file, model.step == .file, !store.isReadOnly { await model.open(file) }
        }
        // Every change to the mapping or the target re-reads the file. The
        // pause lets a value being typed settle; a change during it cancels
        // this run and starts the next.
        .task(id: model.previewInput) {
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            await model.refreshPreview()
        }
        .alert(
            String(localized: "Some rows may already be in another wallet"),
            isPresented: $confirmingUnticked
        ) {
            Button(String(localized: "Tick and check again")) { model.tickLookalikes() }
            Button(String(localized: "Import anyway"), role: .destructive) {
                Task { await model.runImport() }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: untickedMessage)
        }
    }

    /// The wallets advised and not ticked, each with its rows, and what
    /// importing without them does.
    private var untickedMessage: String {
        let wallets = model.lookalikes.map { StatementText.lookalike(rows: $0.rows, wallet: $0.wallet.name) + "." }
        return wallets.joined(separator: "\n") + "\n\n"
            + String(localized: "Imported now, they will be there twice, and importing the file again will not fix it. Ticked under Duplicates also in, their entries are matched with the rows first.")
    }

    /// Import, or first the question about the wallets not ticked.
    private func startImport() {
        if model.lookalikes.isEmpty {
            Task { await model.runImport() }
        } else {
            confirmingUnticked = true
        }
    }

    /// A file dropped on the sheet, where its buttons would choose one.
    private var takesDrop: Bool {
        !store.isReadOnly && (model.step == .file || model.step == .mapping)
    }

    // MARK: - Pages

    @ViewBuilder
    private var page: some View {
        switch model.step {
        case .file:
            filePage
        case .mapping:
            ScrollView { StatementMappingEditor(model: model, completion: completion) }
                .scrollBounceBehavior(.basedOnSize)
                .hangingCategoryList(completion)
        case .review:
            StatementReview(model: model, completion: completion)
        case .report:
            if let report = model.report {
                ScrollView { StatementReportView(report: report, replaced: model.replaced) }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    /// What the sheet is for, in the middle of the page; the button that
    /// opens the file panel is the footer's primary, so ↩ opens it.
    private var filePage: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Ink.text3)
                .accessibilityHidden(true)
            Text(String(localized: "Choose a CSV file exported by your bank or card, or drop it here. Nothing is imported before you have reviewed every row."))
                .font(Face.ui(13))
                .foregroundStyle(Ink.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var readOnly: some View {
        VStack(spacing: 6) {
            Text(String(localized: "This vault is shared with you to read, not to change."))
                .foregroundStyle(Ink.text)
            Text(String(localized: "Nothing can be imported into it."))
                .foregroundStyle(Ink.text3)
        }
        .font(Face.ui(13))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Under the page

    /// What went wrong, what still stands between the user and the next
    /// page, or the counts the import would make; under it, quietly, a sync
    /// on its way or one that did not get through.
    @ViewBuilder
    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = model.problem {
                ProblemNote(problem: problem)
            } else if !store.isReadOnly {
                switch model.step {
                case .file, .report:
                    EmptyView()
                case .mapping:
                    mappingStatus
                case .review:
                    reviewStatus
                }
            }
            syncStatus
        }
    }

    /// The sync the import asked for: a quiet line while it runs, so a slow
    /// server never reads as a hang, and a quiet note when it did not get
    /// through, which stops nothing.
    @ViewBuilder
    private var syncStatus: some View {
        if model.isSyncing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(String(localized: "Syncing with the server…"))
            }
            .font(Face.ui(11.5))
            .foregroundStyle(Ink.text3)
        } else if !model.changedLines.isEmpty, model.step == .review {
            // The import synced, found the plan changed and wrote nothing.
            FormNote(
                String(localized: "Something changed after syncing: check the rows marked and import again."),
                tone: .warning,
                indented: false
            )
        } else if model.previewWasStale, model.step == .review {
            // ↩ came before the preview of the last change: nothing written.
            FormNote(
                String(localized: "The preview was not up to date: nothing was written. Check it and import again."),
                tone: .warning,
                indented: false
            )
        } else if model.syncFailed, model.step != .file {
            FormNote(
                String(localized: "Not synced first: rows imported on another device may not show as imported yet."),
                indented: false
            )
        }
    }

    @ViewBuilder
    private var mappingStatus: some View {
        if !model.mappingIsComplete {
            FormNote(String(localized: "Choose the date and amount columns"), indented: false)
        } else if model.walletId == nil {
            FormNote(String(localized: "Choose the wallet the statement belongs to"), indented: false)
        } else if let problem = model.previewProblem {
            ProblemNote(problem: problem)
        } else if model.preview != nil {
            StatementCountsLine(counts: model.counts)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private var reviewStatus: some View {
        if let problem = model.previewProblem {
            ProblemNote(problem: problem)
        } else {
            // The core's advice to search one more wallet, ticked in a click.
            LookalikeNotes(model: model, indented: false)
            HStack(spacing: 8) {
                StatementCountsLine(counts: model.counts)
                Spacer(minLength: 8)
                if model.isPreviewing || model.isImporting {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    // MARK: - Footer

    /// Cancel (esc), the way back, and the page's next move (↩). On the
    /// review, esc goes back to the columns rather than closing the sheet,
    /// so a stray esc never throws the mapping away; and while a CATEGORY
    /// field's list is open, on the review or in a description rule, both
    /// keys are the list's (`completing`), or ↩ would pick and move on at
    /// once.
    ///
    /// An import with nothing new to add still runs when it moves rows
    /// entered by hand into the statement's wallet.
    @ViewBuilder
    private var buttons: some View {
        if store.isReadOnly {
            FormPrimaryButton(title: String(localized: "Done")) { dismiss() }
        } else {
            switch model.step {
            case .file:
                FormCancelButton { dismiss() }
                FormPrimaryButton(title: String(localized: "Choose File…")) { choosingFile = true }
            case .mapping:
                FormCancelButton(shortcut: !completion.isOpen) { dismiss() }
                Button(String(localized: "Choose Another File…")) { choosingFile = true }
                    .buttonStyle(.chrome(.bordered))
                FormPrimaryButton(title: String(localized: "Preview"), shortcut: !completion.isOpen) { model.step = .review }
                    .disabled(model.preview == nil || model.previewProblem != nil)
            case .review:
                FormCancelButton(title: String(localized: "Back"), shortcut: !completion.isOpen) { model.step = .mapping }
                    .disabled(model.isImporting)
                FormPrimaryButton(title: importTitle, shortcut: !completion.isOpen) {
                    startImport()
                }
                .disabled(!model.counts.writesAnything || model.isImporting || model.isPreviewing || model.preview == nil)
            case .report:
                FormPrimaryButton(title: String(localized: "Done")) { dismiss() }
            }
        }
    }

    /// What the review's ↩ does: import the rows it writes (new ones and
    /// transfers replacing an entry), or, with none, move the rows typed by
    /// hand that the statement found elsewhere, or else confirm the matches
    /// kept as they are.
    private var importTitle: String {
        let counts = model.counts
        if counts.written == 0 && counts.moves > 0 {
            return String(localized: "Move \(counts.moves) rows")
        }
        let matches = counts.possibleDuplicates + counts.matchedTransfers
        if counts.written == 0 && matches > 0 {
            return String(localized: "Confirm \(matches) matches")
        }
        return String(localized: "Import \(counts.written) rows")
    }
}

// MARK: - Pieces

/// `1 File · 2 Columns · 3 Preview · 4 Report` under the title, over a
/// hairline: the page on screen in `text` with its number in the accent,
/// the others in `text3`, and the file's name on the right. A step the
/// model can reach (`StatementImportModel.isReachable`) is a button; one
/// ahead of the work done is plain text, so it cannot be clicked.
private struct StepStrip: View {
    let model: StatementImportModel

    private static let steps: [(StatementImportModel.Step, String)] = [
        (.file, String(localized: "File")),
        (.mapping, String(localized: "Columns")),
        (.review, String(localized: "Preview")),
        (.report, String(localized: "Report")),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, entry in
                if index > 0 {
                    Text(verbatim: "\u{00B7}")
                        .foregroundStyle(Ink.text3)
                        .padding(.horizontal, 8)
                        .accessibilityHidden(true)
                }
                StepItem(
                    number: index + 1,
                    title: entry.1,
                    isCurrent: entry.0 == model.step,
                    isReachable: model.isReachable(entry.0)
                ) {
                    model.step = entry.0
                }
            }
            Spacer(minLength: 16)
            if let fileName = model.fileName {
                Text(fileName)
                    .font(Face.ui(11.5))
                    .foregroundStyle(Ink.text3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .font(Face.ui(12, .medium))
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// One step of the strip. The pointer over a step that can be reached
/// lifts it to `text2`, the only hint that it is a button.
private struct StepItem: View {
    let number: Int
    let title: String
    let isCurrent: Bool
    let isReachable: Bool
    let go: () -> Void

    @State private var hovered = false

    var body: some View {
        if isReachable && !isCurrent {
            Button(action: go) { label }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isButton)
                .explained(String(localized: "Goes to this step"))
        } else {
            label
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
    }

    private var label: some View {
        HStack(spacing: 5) {
            Text(verbatim: String(number))
                .foregroundStyle(isCurrent ? Ink.accent : Ink.text3)
            Text(title)
                .foregroundStyle(isCurrent ? Ink.text : (hovered && isReachable ? Ink.text2 : Ink.text3))
        }
        .contentShape(Rectangle())
    }
}

/// A problem as every form sheet shows one: the headline beside the
/// caution triangle, the core's own words under it.
private struct ProblemNote: View {
    let problem: StatementImportProblem

    var body: some View {
        FormNote(
            problem.headline,
            tone: .warning,
            detail: problem.detail.isEmpty ? nil : problem.detail,
            indented: false
        )
    }
}

/// `To import 4 · Already imported 0 · Skipped 4 · Invalid 0 · Rounded 0`:
/// the preview's counts as the import will make them, as a status line,
/// with the invalid rows in the negative ink and the zeros dimmed. The rows
/// matched to a transaction already in the vault, and the ones of those to
/// be moved, follow only when there are any.
private struct StatementCountsLine: View {
    let counts: StatementImportModel.Counts

    var body: some View {
        StatusLine(items: items)
            .help(String(localized: "What importing now would do with the file's rows; the ? beside a row says why it counts where it does"))
    }

    private var items: [StatusItem] {
        let always: [(String, Int, Color)] = [
            (String(localized: "To import"), counts.new, Ink.text),
            (String(localized: "Already imported"), counts.alreadyImported, Ink.text),
            (String(localized: "Skipped"), counts.skipped, Ink.text),
            (String(localized: "Invalid"), counts.invalid, Ink.negative),
            (String(localized: "Rounded"), counts.rounded, Ink.text),
        ]
        let whenAny: [(String, Int, Color)] = [
            (String(localized: "Possible duplicates"), counts.possibleDuplicates, Ink.text),
            (String(localized: "Transfers already there"), counts.matchedTransfers, Ink.text),
            (String(localized: "To move"), counts.moves, Ink.text),
            (String(localized: "To replace"), counts.replaces, Ink.text),
        ]
        return (always + whenAny.filter { $0.1 > 0 }).map { label, value, tint in
            StatusItem(label: label, value: String(value), tint: value == 0 ? Ink.text3 : tint)
        }
    }
}
