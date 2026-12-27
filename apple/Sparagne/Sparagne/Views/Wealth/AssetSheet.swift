import SwiftUI
import SparagneCore

/// «Nuova casa» and «Modifica casa»: the name, the deed price and date, who
/// owns it in what shares, the mortgage on it and a note, with what it is
/// worth today beside them. One save writes the home and the loan's link.
struct AssetSheet: View {
    let store: AppStore
    /// `nil` for a new home.
    let asset: AssetView?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: AssetDraft
    @State private var working = false

    init(store: AppStore, asset: AssetView?) {
        self.store = store
        self.asset = asset
        if let asset {
            var draft = AssetDraft(asset: asset)
            draft.loanId = store.loans.first { $0.assetId == asset.id && !$0.archived }?.id
            _draft = State(initialValue: draft)
        } else {
            _draft = State(initialValue: AssetDraft(today: Date(), owner: store.currentAuthor))
        }
    }

    private var isNew: Bool { asset == nil }
    private var value: Int64? { try? draft.valueAmount(currency: store.currency).get() }

    /// The active loans that may go on this home: on no home yet, or on this
    /// one.
    private var loans: [LoanView] {
        store.loans.filter { !$0.archived && ($0.assetId == nil || ($0.assetId == asset?.id && asset != nil)) }
    }

    var body: some View {
        FormSheet(
            isNew ? String(localized: "New home") : String(localized: "Edit home"),
            subtitle: String(localized: "A home counts at its deed price: what it is worth is the price less the mortgage still owed on it."),
            width: 640
        ) {
            FormGroup {
                FormRow(String(localized: "Name")) {
                    FormTextField(label: String(localized: "Name"), text: $draft.name).frame(width: Metrics.scaled(260))
                }
                FormRow(String(localized: "Deed price")) {
                    UnitField(label: String(localized: "Deed price"), text: $draft.value, unit: "\u{20AC}").frame(width: Metrics.scaled(160))
                }
                FormNote(String(localized: "Only the deed: no notary, agency or taxes. It does not follow the market."))
                FormRow(String(localized: "Deed date")) {
                    LoanDayField(label: String(localized: "Deed date"), date: $draft.acquiredOn).frame(width: Metrics.scaled(200))
                }
                FormRow(String(localized: "Owned by"), alignment: .top) {
                    OwnersField(draft: $draft.owners, people: store.assignablePeople)
                }
                FormNote(String(localized: "The deed's shares: they split the value, the mortgage and what the home is worth."))
                FormRow(String(localized: "Mortgage")) {
                    FormMenu(label: String(localized: "Mortgage"), value: loanTitle(draft.loanId)) {
                        Button(String(localized: "home.mortgage.none", defaultValue: "None")) { draft.loanId = nil }
                        if !loans.isEmpty { Divider() }
                        ForEach(loans, id: \.id) { loan in
                            Button(loanTitle(loan.id)) { draft.loanId = loan.id }
                        }
                    }
                    .frame(width: Metrics.scaled(300))
                }
                FormNote(String(localized: "Active loans on no other home. The mortgage takes the home's shares."))
                FormRow(String(localized: "Note")) {
                    FormTextField(label: String(localized: "Note"), text: $draft.note, prompt: String(localized: "optional"))
                }
            }
            previewGroup
        } footer: {
            footerNote
            FormCancelButton { dismiss() }
                .disabled(working)
            FormPrimaryButton(title: isNew ? String(localized: "Create home") : String(localized: "Save")) {
                submit()
            }
            .disabled(!canSubmit || working)
        }
    }

    // MARK: - Words

    /// «Mutuo casa · 152.490,96»: the loan and its debt today.
    private func loanTitle(_ id: Uuid?) -> String {
        guard let id, let loan = store.loans.first(where: { $0.id == id }) else {
            return String(localized: "home.mortgage.none", defaultValue: "None")
        }
        guard let residual = store.loanOverview.first(where: { $0.loanId == id })?.residual else { return loan.name }
        return "\(loan.name) \u{00B7} \(LedgerMoney.bare(residual))"
    }

    // MARK: - Preview

    /// Valore, Debito residuo, Patrimonio nella casa and each owner's part of
    /// the value, once the price reads.
    @ViewBuilder
    private var previewGroup: some View {
        if let value {
            let debt = draft.loanId.flatMap { id in store.loanOverview.first { $0.loanId == id }?.residual } ?? 0
            let owners = (try? draft.owners.shares().get()) ?? []
            VStack(alignment: .leading, spacing: 8) {
                PreviewBlock(figures: [
                    PreviewFigure(label: String(localized: "Value"), value: WealthText.euro(value)),
                    PreviewFigure(label: String(localized: "Remaining debt"), value: WealthText.euro(debt)),
                    PreviewFigure(
                        label: String(localized: "Equity in the home"),
                        value: WealthText.euro(value - debt),
                        caption: value - debt < 0 ? String(localized: "the mortgage owes more than the deed") : nil
                    ),
                ])
                if owners.count > 1 {
                    FormNote(
                        String(localized: "Shares of the value: \(Self.parts(of: value, owners: owners))"),
                        indented: false
                    )
                }
            }
        }
    }

    /// «matteo 125.000,00 · elisa 125.000,00».
    private static func parts(of value: Int64, owners: [OwnerShare]) -> String {
        owners.map { owner in
            let part = OwnersText.part(of: value, owners: owners, person: owner.person) ?? 0
            return "\(owner.person) \(LedgerMoney.bare(part))"
        }
        .joined(separator: " \u{00B7} ")
    }

    // MARK: - Footer

    /// What is missing or wrong, else what saving does beside the home.
    @ViewBuilder
    private var footerNote: some View {
        let words: (String, Bool)? = if let error {
            error
        } else if draft.loanId != nil, draft.loanId != linkedLoanId {
            (String(localized: "also puts the mortgage on the home"), false)
        } else {
            nil
        }
        Text(words?.0 ?? "")
            .font(Face.ui(11.5))
            .foregroundStyle(words?.1 == true ? Ink.negative : Ink.text3)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The first thing that stops the save, and whether it is a mistake
    /// rather than a field still empty.
    private var error: (String, Bool)? {
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty {
            return (String(localized: "Name the home"), false)
        }
        if case .failure = draft.valueAmount(currency: store.currency) {
            let blank = draft.value.trimmingCharacters(in: .whitespaces).isEmpty
            return blank
                ? (String(localized: "Type the deed price"), false)
                : (String(localized: "The deed price must be an amount above zero"), true)
        }
        if case .failure(let error) = draft.owners.shares() {
            return (OwnersFieldText.error(error), true)
        }
        return nil
    }

    /// The loan on this home when the sheet opened.
    private var linkedLoanId: Uuid? {
        asset.flatMap { asset in store.loans.first { $0.assetId == asset.id && !$0.archived }?.id }
    }

    private var canSubmit: Bool { error == nil }

    private func submit() {
        guard !working, canSubmit else { return }
        $working.run {
            let saved = if let asset {
                await store.updateAsset(asset, draft: draft)
            } else {
                await store.createAsset(draft)
            }
            if saved { dismiss() }
        }
    }
}
