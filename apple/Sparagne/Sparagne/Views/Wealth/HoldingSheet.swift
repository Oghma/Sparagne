import SwiftUI
import SparagneCore

/// «Nuovo investimento» and «Modifica investimento»: what it is, how many,
/// the price, what was paid and who owns it, with what it is worth below.
/// A coin, or the listing of a fund or a share, is looked up at its price
/// service, which then gives the price.
struct HoldingSheet: View {
    let store: AppStore
    /// `nil` for a new investment.
    let holding: HoldingView?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: HoldingDraft
    @State private var search = PriceSearch()
    @State private var working = false

    init(store: AppStore, holding: HoldingView?) {
        self.store = store
        self.holding = holding
        _draft = State(initialValue: holding.map { HoldingDraft(holding: $0) } ?? HoldingDraft(owner: store.currentAuthor))
    }

    private var isNew: Bool { holding == nil }
    private var isCrypto: Bool { draft.kind == .crypto }

    var body: some View {
        FormSheet(
            isNew ? String(localized: "New investment") : String(localized: "Edit investment"),
            subtitle: String(localized: "It counts in the net worth and stays out of the Ledger. Take the money moved to the broker out of its wallet with an expense, or it counts twice."),
            width: 640
        ) {
            FormGroup {
                FormRow(String(localized: "Kind")) {
                    FormPicker(
                        label: String(localized: "Kind"),
                        selection: $draft.kind,
                        options: [.etf, .crypto, .security],
                        title: { HoldingRow.kind($0) }
                    )
                    .frame(width: Metrics.scaled(160))
                }
                if isCrypto { coinRows } else { listingRows }
                FormRow(String(localized: "Name")) {
                    FormTextField(label: String(localized: "Name"), text: $draft.name).frame(width: Metrics.scaled(300))
                }
                if draft.isDerived {
                    FormValueRow(String(localized: "Quantity"), value: draft.quantity)
                        .explained(WealthHint.derivedQuantity)
                } else {
                    FormRow(String(localized: "Quantity"), help: WealthHint.holdingQuantity) {
                        UnitField(label: String(localized: "Quantity"), text: $draft.quantity).frame(width: Metrics.scaled(160))
                    }
                    if isNew {
                        FormNote(String(localized: "Leave it empty to write the purchases one by one: from its panel, or as the installments of a savings plan."))
                    }
                }
                FormRow(String(localized: "Price of one"), help: WealthHint.holdingPrice) {
                    UnitField(label: String(localized: "Price of one"), text: $draft.price, unit: "\u{20AC}")
                        .frame(width: Metrics.scaled(160))
                }
                FormNote(draft.priceNote)
                if draft.isDerived {
                    FormValueRow(
                        String(localized: "Invested"),
                        value: draft.invested.isBlank ? TransactionRow.placeholder : "\(draft.invested) \u{20AC}"
                    )
                    .explained(WealthHint.derivedInvested)
                } else {
                    FormRow(String(localized: "Invested"), help: WealthHint.invested) {
                        UnitField(
                            label: String(localized: "Invested"), text: $draft.invested, unit: "\u{20AC}",
                            prompt: String(localized: "optional")
                        )
                        .frame(width: Metrics.scaled(160))
                    }
                }
                FormRow(String(localized: "Owned by"), alignment: .top) {
                    OwnersField(draft: $draft.owners, people: store.assignablePeople)
                }
                FormRow(String(localized: "Note")) {
                    FormTextField(label: String(localized: "Note"), text: $draft.note, prompt: String(localized: "optional"))
                }
            }
            if let value = draft.value {
                PreviewBlock(figures: figures(value))
            }
        } footer: {
            FormFooterNote(draft.problem(currency: store.currency))
            FormCancelButton { dismiss() }
                .disabled(working)
            FormPrimaryButton(title: isNew ? String(localized: "Add investment") : String(localized: "Save")) {
                submit()
            }
            .disabled(!canSubmit || working)
        }
    }

    // MARK: - Where the price comes from

    /// The symbol with its search, then the coin picked among the ones found:
    /// a symbol is not one coin's alone.
    @ViewBuilder
    private var coinRows: some View {
        FormRow(String(localized: "Symbol")) {
            HStack(spacing: 8) {
                FormTextField(label: String(localized: "Symbol"), text: $draft.symbol, prompt: "BTC")
                    .frame(width: Metrics.scaled(160))
                lookUpButton(WealthHint.lookUpCoin)
            }
        }
        foundRow(String(localized: "Coin"), help: WealthHint.coin)
    }

    /// The ISIN with its search, then the listing picked among the ones found:
    /// a fund is on more than one exchange, not always in euros.
    @ViewBuilder
    private var listingRows: some View {
        FormRow(String(localized: "ISIN")) {
            HStack(spacing: 8) {
                FormTextField(label: String(localized: "ISIN"), text: $draft.isin, prompt: String(localized: "optional"))
                    .frame(width: Metrics.scaled(160))
                lookUpButton(WealthHint.lookUpListing)
            }
        }
        FormRow(String(localized: "Symbol")) {
            FormTextField(label: String(localized: "Symbol"), text: $draft.symbol, prompt: String(localized: "optional"))
                .frame(width: Metrics.scaled(160))
        }
        foundRow(String(localized: "Listing"), help: WealthHint.listing)
    }

    private func lookUpButton(_ hint: String) -> some View {
        Button(String(localized: "Look up")) { lookUp() }
            .buttonStyle(.chrome(.bordered))
            .disabled(draft.searchWords.isEmpty || search.isSearching)
            .explained(hint)
    }

    /// What the search found, to choose from, and the way back to a price
    /// typed by hand.
    @ViewBuilder
    private func foundRow(_ label: String, help: String) -> some View {
        let service = draft.priceService
        let found = search.candidates(at: service)
        FormRow(label, help: help) {
            HStack(spacing: 8) {
                FormMenu(label: label, value: search.title(of: draft.coinId, at: service)) {
                    ForEach(found) { candidate in
                        Button(candidate.title) { search.choose(candidate, into: &draft) }
                    }
                }
                .frame(width: Metrics.scaled(300))
                .disabled(found.isEmpty)
                if draft.coinId != nil {
                    Button(String(localized: "Unlink")) { draft.unlinkPrice() }
                        .buttonStyle(.chrome(.ghost))
                        .explained(WealthHint.unlinkPrice)
                }
            }
        }
        if let note = search.note(at: service) {
            FormNote(note)
        } else if draft.offersListing {
            FormNote(WealthHint.linkPrice)
        }
    }

    private func lookUp() {
        let (words, service) = (draft.searchWords, draft.priceService)
        Task { await search.search(words, at: service, on: store.holdingPrices.sources[service]) }
    }

    // MARK: - Preview

    private func figures(_ value: Int64) -> [PreviewFigure] {
        var figures = [PreviewFigure(label: String(localized: "Value"), value: WealthText.euro(value))]
        if let invested = MoneyInput.amount(draft.invested, currency: store.currency) {
            figures.append(PreviewFigure(
                label: String(localized: "Gain or loss"),
                value: HoldingRow.gain(value - invested, of: invested),
                tint: value < invested ? Ink.negative : Ink.text
            ))
        }
        return figures
    }

    // MARK: - Footer

    private var canSubmit: Bool { draft.problem(currency: store.currency) == nil }

    private func submit() {
        guard !working, canSubmit else { return }
        $working.run {
            let saved = if let holding {
                await store.updateHolding(holding, draft: draft)
            } else {
                await store.createHolding(draft)
            }
            if saved { dismiss() }
        }
    }
}
