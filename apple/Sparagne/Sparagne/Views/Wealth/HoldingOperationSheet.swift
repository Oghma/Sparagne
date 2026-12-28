import SwiftUI
import SparagneCore

/// «Acquisto o vendita»: the day, how many, the total or the price of one,
/// and the fee, with what follows from them below.
struct HoldingOperationSheet: View {
    let store: AppStore
    let holding: HoldingView
    /// `nil` for a new one.
    let operation: HoldingOperationView?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: HoldingOperationDraft
    @State private var working = false

    init(store: AppStore, holding: HoldingView, operation: HoldingOperationView?) {
        self.store = store
        self.holding = holding
        self.operation = operation
        _draft = State(initialValue: operation.map { HoldingOperationDraft($0.operation) } ?? HoldingOperationDraft())
    }

    var body: some View {
        FormSheet(
            operation == nil ? String(localized: "Purchase or sale") : String(localized: "Edit purchase or sale"),
            subtitle: String(localized: "\(holding.details.name). It writes nothing in the Ledger: take the money moved to the broker out of its wallet with an expense, or it counts twice."),
            width: 560
        ) {
            SegmentedStrip(
                options: [OperationKind.buy, .sell],
                selection: $draft.kind,
                label: { HoldingText.kind($0) },
                name: String(localized: "Kind"),
                fixed: true
            )
            // An installment of the plan is a purchase.
            .disabled(operation?.planDate != nil)
            FormGroup {
                FormRow(String(localized: "Date")) {
                    LoanDayField(label: String(localized: "Date"), date: $draft.date).frame(width: Metrics.scaled(200))
                }
                FormRow(String(localized: "Quantity"), help: WealthHint.holdingQuantity) {
                    UnitField(label: String(localized: "Quantity"), text: $draft.quantity).frame(width: Metrics.scaled(160))
                }
                FormRow(String(localized: "Amount")) {
                    HStack(spacing: 10) {
                        UnitField(label: moneyLabel(draft.basis), text: $draft.money, unit: "\u{20AC}")
                            .frame(width: Metrics.scaled(160))
                        SegmentedStrip(
                            options: HoldingOperationDraft.Basis.allCases,
                            selection: $draft.basis,
                            label: { moneyLabel($0) },
                            name: String(localized: "What the amount is"),
                            fixed: true,
                            tip: { $0 == .total ? WealthHint.operationTotal : WealthHint.operationPrice }
                        )
                    }
                }
                FormRow(String(localized: "Fee"), help: WealthHint.operationFee) {
                    UnitField(label: String(localized: "Fee"), text: $draft.fee, unit: "\u{20AC}", prompt: "0,00")
                        .frame(width: Metrics.scaled(160))
                }
                FormRow(String(localized: "Note")) {
                    FormTextField(label: String(localized: "Note"), text: $draft.note, prompt: String(localized: "optional"))
                }
            }
            PreviewBlock(figures: figures, columns: 3)
        } footer: {
            FormFooterNote(draft.problem(of: holding, replacing: operation))
            FormCancelButton { dismiss() }
                .disabled(working)
            FormPrimaryButton(title: operation == nil ? String(localized: "Add") : String(localized: "Save")) { submit() }
                .disabled(checked == nil || working)
        }
    }

    private var checked: HoldingOperation? {
        try? draft.operation(of: holding, replacing: operation).get()
    }

    private func moneyLabel(_ basis: HoldingOperationDraft.Basis) -> String {
        basis == .total ? String(localized: "Total") : String(localized: "Price of one")
    }

    private var figures: [PreviewFigure] {
        let figures = draft.figures
        return [
            PreviewFigure(
                label: String(localized: "Price of one"),
                value: figures.price.map { HoldingText.price($0) } ?? TransactionRow.placeholder
            ),
            PreviewFigure(
                label: String(localized: "Total"),
                value: figures.amount.map(WealthText.euro) ?? TransactionRow.placeholder
            ),
            PreviewFigure(
                label: draft.kind == .buy ? String(localized: "Paid, fee included") : String(localized: "Received, fee off"),
                value: draft.settled.map(WealthText.euro) ?? TransactionRow.placeholder
            ),
        ]
    }

    private func submit() {
        guard !working, let checked else { return }
        $working.run {
            let saved = if let operation {
                await store.updateHoldingOperation(operation, to: checked, of: holding)
            } else {
                await store.addHoldingOperation(checked, to: holding)
            }
            if saved { dismiss() }
        }
    }
}

/// «Già posseduti»: what was held before the first operation written here.
struct HoldingOpeningSheet: View {
    let store: AppStore
    let holding: HoldingView

    @Environment(\.dismiss) private var dismiss
    @State private var draft: HoldingOpeningDraft
    @State private var working = false

    init(store: AppStore, holding: HoldingView) {
        self.store = store
        self.holding = holding
        _draft = State(initialValue: HoldingOpeningDraft(holding.details))
    }

    var body: some View {
        FormSheet(String(localized: "Already held"), subtitle: WealthHint.opening, width: 480) {
            FormGroup {
                FormRow(String(localized: "Quantity"), help: WealthHint.holdingQuantity) {
                    UnitField(label: String(localized: "Quantity"), text: $draft.quantity).frame(width: Metrics.scaled(160))
                }
                FormRow(String(localized: "Invested"), help: WealthHint.invested) {
                    UnitField(
                        label: String(localized: "Invested"), text: $draft.invested, unit: "\u{20AC}",
                        prompt: String(localized: "optional")
                    )
                    .frame(width: Metrics.scaled(160))
                }
            }
        } footer: {
            FormFooterNote(problem)
            FormCancelButton { dismiss() }
                .disabled(working)
            FormPrimaryButton(title: String(localized: "Save")) { submit() }
                .disabled(problem != nil || working)
        }
    }

    private var problem: DraftNote? {
        guard case .failure(let error) = draft.patch(of: holding) else { return nil }
        return DraftNote(error)
    }

    private func submit() {
        guard !working, case .success(let patch) = draft.patch(of: holding) else { return }
        $working.run {
            if await store.updateHoldingOpening(patch, of: holding) { dismiss() }
        }
    }
}
