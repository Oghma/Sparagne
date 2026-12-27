import SwiftUI
import SparagneCore

/// «Nuovo investimento» and «Modifica investimento»: what it is, how many,
/// the price, what was paid and who owns it, with what it is worth below.
/// A coin is looked up at the price service, which then gives its price.
struct HoldingSheet: View {
    let store: AppStore
    /// `nil` for a new investment.
    let holding: HoldingView?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: HoldingDraft
    @State private var search = CoinSearch()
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
                if isCrypto { coinRows }
                FormRow(String(localized: "Name")) {
                    FormTextField(label: String(localized: "Name"), text: $draft.name).frame(width: Metrics.scaled(300))
                }
                if !isCrypto {
                    FormRow(String(localized: "ISIN")) {
                        FormTextField(label: String(localized: "ISIN"), text: $draft.isin, prompt: String(localized: "optional"))
                            .frame(width: Metrics.scaled(160))
                    }
                    FormRow(String(localized: "Symbol")) {
                        FormTextField(label: String(localized: "Symbol"), text: $draft.symbol, prompt: String(localized: "optional"))
                            .frame(width: Metrics.scaled(160))
                    }
                }
                FormRow(String(localized: "Quantity"), help: WealthHint.holdingQuantity) {
                    UnitField(label: String(localized: "Quantity"), text: $draft.quantity).frame(width: Metrics.scaled(160))
                }
                FormRow(String(localized: "Price of one"), help: WealthHint.holdingPrice) {
                    UnitField(label: String(localized: "Price of one"), text: $draft.price, unit: "\u{20AC}")
                        .frame(width: Metrics.scaled(160))
                }
                FormNote(draft.priceNote)
                FormRow(String(localized: "Invested"), help: WealthHint.invested) {
                    UnitField(
                        label: String(localized: "Invested"), text: $draft.invested, unit: "\u{20AC}",
                        prompt: String(localized: "optional")
                    )
                    .frame(width: Metrics.scaled(160))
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

    // MARK: - The coin

    /// The symbol with its search, then the coin picked among the ones found:
    /// a symbol is not one coin's alone.
    @ViewBuilder
    private var coinRows: some View {
        FormRow(String(localized: "Symbol")) {
            HStack(spacing: 8) {
                FormTextField(label: String(localized: "Symbol"), text: $draft.symbol, prompt: "BTC")
                    .frame(width: Metrics.scaled(160))
                Button(String(localized: "Look up")) { lookUp() }
                    .buttonStyle(.chrome(.bordered))
                    .disabled(draft.searchWords.isEmpty || search.isSearching)
                    .explained(WealthHint.lookUpCoin)
            }
        }
        FormRow(String(localized: "Coin"), help: WealthHint.coin) {
            FormMenu(label: String(localized: "Coin"), value: search.title(of: draft.coinId)) {
                ForEach(search.coins) { coin in
                    Button(CoinSearch.title(coin)) { draft.pick(coin) }
                }
            }
            .frame(width: Metrics.scaled(300))
            .disabled(search.coins.isEmpty)
        }
        if let note = search.note {
            FormNote(note)
        }
    }

    private func lookUp() {
        let words = draft.searchWords
        Task { await search.search(words, on: store.holdingPrices.service) }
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
