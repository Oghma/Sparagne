import SwiftUI
import SparagneCore

/// The Patrimonio's inspector on an investment: where it stands today, its
/// savings plan with the installments that wait, and what was bought and
/// sold. What needs something typed opens a sheet of the window; the rest acts
/// at once, and Edit ▸ Undo takes it back.
struct HoldingInspector: View {
    let store: AppStore
    @Environment(WindowCommands.self) private var commands
    /// The row of the table, with the PERSONA's part when one is picked.
    let row: HoldingRow
    let today: NaiveDate

    /// A command in flight: the buttons wait for it.
    @State private var working = false

    private var holding: HoldingView { row.holding }
    /// An archived investment is restored before it changes.
    private var editable: Bool { store.canWrite && !holding.archived }

    /// How many of the installments waiting are listed: the review has all.
    private static let mostDue = 4
    /// How many of the last skipped can be asked for again.
    private static let mostSkipped = 2

    var body: some View {
        InspectorShell(
            title: holding.details.name,
            subtitle: HoldingText.position(holding),
            footerDisabled: working
        ) {
            if store.canWrite { moreMenu }
        } content: {
            todayGroup
            if !holding.archived { planGroup }
            operationsGroup
            if let note = holding.details.note, !note.isEmpty {
                FormGroup(String(localized: "Note")) {
                    Text(note)
                        .font(Face.row)
                        .foregroundStyle(Ink.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        } footer: {
            if editable {
                Button {
                    commands.send(.holdingSheet(.operation(holding.id, nil)))
                } label: {
                    Text(String(localized: "Add a purchase or a sale\u{2026}")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.chrome())
                .explained(WealthHint.addOperation)
            } else if store.canWrite {
                Button(String(localized: "Restore")) {
                    $working.run { await store.setHoldingArchived(holding, false) }
                }
                .buttonStyle(.chrome(.ghost, small: true))
            }
        }
    }

    // MARK: - Heading

    private var moreMenu: some View {
        Menu {
            if holding.archived {
                Button(String(localized: "Restore")) {
                    $working.run { await store.setHoldingArchived(holding, false) }
                }
            } else {
                Button(String(localized: "Edit\u{2026}")) { commands.send(.editHolding(holding.id)) }
                Divider()
                Button(String(localized: "Archive"), role: .destructive) {
                    $working.run { await store.setHoldingArchived(holding, true) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink.text2)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(working)
        .accessibilityLabel(String(localized: "More actions"))
        .explained(holding.archived
            ? String(localized: "Restore the investment")
            : String(localized: "Edit the investment, or archive it"))
    }

    // MARK: - A oggi

    private var todayGroup: some View {
        let hasOperations = !holding.operations.isEmpty
        let gain = holding.value.flatMap { value in holding.invested.map { value - $0 } }
        return FormGroup(String(localized: "As of today")) {
            VStack(spacing: 0) {
                WealthFact(
                    String(localized: "Quantity"),
                    ExactNumber.shown(holding.quantity),
                    help: hasOperations ? WealthHint.derivedQuantity : WealthHint.holdingQuantity
                )
                WealthFact(
                    String(localized: "Price"),
                    holding.price.map { "\(HoldingText.price($0.price)) \u{00B7} \(RecurringDayText.short($0.date, today: today))" }
                        ?? TransactionRow.placeholder,
                    tint: row.isStale ? Ink.warning : Ink.text,
                    help: row.priceNote ?? WealthHint.holdingPrice
                )
                WealthFact(
                    String(localized: "Value"),
                    holding.value.map(LedgerMoney.bare) ?? TransactionRow.placeholder,
                    help: WealthHint.holdingValue
                )
                if let share = row.share, share < AllocationPercent.full, let part = row.value {
                    WealthFact(
                        String(localized: "their part (\(OwnersText.percent(share)))"),
                        LedgerMoney.bare(part),
                        tint: Ink.text2
                    )
                }
                WealthFact(
                    String(localized: "Invested"),
                    holding.invested.map(LedgerMoney.bare) ?? TransactionRow.placeholder,
                    help: hasOperations ? WealthHint.derivedInvested : WealthHint.invested
                )
                WealthFact(
                    String(localized: "Gain or loss"),
                    HoldingRow.gain(gain, of: holding.invested),
                    tint: (gain ?? 0) < 0 ? Ink.negative : Ink.text,
                    help: WealthHint.gain
                )
                if let realised = holding.realised {
                    WealthFact(
                        String(localized: "From sales"),
                        (realised > 0 ? "+" : "") + LedgerMoney.bare(realised),
                        tint: realised < 0 ? Ink.negative : Ink.text,
                        help: WealthHint.realised
                    )
                }
            }
        }
    }

    // MARK: - PAC

    private var planGroup: some View {
        FormGroup(String(localized: "Savings plan")) {
            if let waiting = store.installments(of: holding.id) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(waiting.plan.describe()).foregroundStyle(Ink.text)
                    Text(HoldingText.planState(waiting)).foregroundStyle(Ink.text3)
                }
                .font(Face.row)
                .accessibilityElement(children: .combine)
                dueRows(waiting)
                skippedRows
                if editable { planButtons(waiting.plan) }
            } else {
                note(String(localized: "If your broker buys it every month, set the plan up here: each installment will wait to be confirmed. Sparagne buys nothing."))
                if editable {
                    plusButton(String(localized: "Set up a savings plan\u{2026}"), hint: WealthHint.setUpPlan) {
                        commands.send(.holdingSheet(.plan(holding.id)))
                    }
                }
            }
        }
    }

    /// The oldest installments that wait, each to skip, and the review that
    /// confirms them all.
    @ViewBuilder
    private func dueRows(_ waiting: HoldingInstallments) -> some View {
        if !waiting.due.isEmpty {
            let hidden = waiting.due.count - Self.mostDue
            VStack(spacing: 0) {
                ForEach(waiting.due.prefix(Self.mostDue), id: \.self) { date in
                    HStack(spacing: 6) {
                        Circle().fill(Ink.accent).frame(width: 5, height: 5).accessibilityHidden(true)
                        Text(HoldingText.day(date, today: today)).foregroundStyle(Ink.text).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(LedgerMoney.bare(waiting.plan.amount)).foregroundStyle(Ink.text)
                        if editable {
                            Button(String(localized: "Skip")) {
                                $working.run { await store.skipInstallments([date], of: holding) }
                            }
                            .buttonStyle(.chrome(.ghost, small: true))
                            .disabled(working)
                            .explained(WealthHint.skipInstallment)
                        }
                    }
                    .font(Face.row)
                    .frame(minHeight: 24)
                    .overlay(alignment: .bottom) { DashedRule() }
                }
            }
            if hidden > 0 {
                note(String(localized: "and \(hidden) more to confirm"))
            }
            if editable {
                Button(String(localized: "Confirm\u{2026}")) {
                    commands.send(.holdingSheet(.installments(holding.id)))
                }
                .buttonStyle(AccentOutlineButtonStyle())
                .disabled(working)
                .explained(WealthHint.reviewInstallments)
            }
        }
    }

    /// The last installments skipped, to ask for again.
    @ViewBuilder
    private var skippedRows: some View {
        let skipped = holding.skipped.suffix(Self.mostSkipped).reversed()
        if editable, !skipped.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(skipped), id: \.self) { date in
                    let day = HoldingText.day(date, today: today)
                    HStack(spacing: 6) {
                        Text(String(localized: "Skipped \u{00B7} \(day)")).foregroundStyle(Ink.text3).lineLimit(1)
                        Spacer(minLength: 4)
                        SetupIconButton(
                            symbol: "arrow.uturn.backward",
                            help: WealthHint.reopenInstallment,
                            label: String(localized: "Ask for \(day) again")
                        ) {
                            $working.run { await store.reopenInstallment(date, of: holding) }
                        }
                        .disabled(working)
                    }
                    .font(Face.row)
                    .frame(minHeight: 24)
                    .overlay(alignment: .bottom) { DashedRule() }
                }
            }
        }
    }

    private func planButtons(_ plan: HoldingPlan) -> some View {
        let isPaused = plan.pausedFrom != nil
        return HStack(spacing: 4) {
            Button(String(localized: "Edit\u{2026}")) { commands.send(.holdingSheet(.plan(holding.id))) }
            Button(isPaused ? String(localized: "Resume") : String(localized: "Pause")) {
                $working.run { await store.setHoldingPlanPaused(!isPaused, of: holding) }
            }
            .explained(isPaused ? WealthHint.resumePlan : WealthHint.pausePlan)
            Button(String(localized: "Remove")) {
                $working.run { await store.setHoldingPlan(nil, of: holding) }
            }
            .explained(WealthHint.removePlan)
        }
        .buttonStyle(.chrome(.ghost, small: true))
        .padding(.leading, -8)
        .disabled(working)
    }

    // MARK: - Acquisti e vendite

    /// The last first, and what was held before them all at the end.
    private var operationsGroup: some View {
        let hasOpening = ExactNumber.value(holding.details.quantity) > 0
        return FormGroup(String(localized: "Purchases and sales")) {
            if holding.operations.isEmpty, !hasOpening {
                note(String(localized: "None yet."))
            }
            VStack(spacing: 0) {
                ForEach(holding.operations.reversed(), id: \.id) { operation in
                    operationRow(operation)
                }
                if hasOpening { openingRow }
            }
            if editable, holding.operations.isEmpty, hasOpening {
                note(String(localized: "The purchases you add count on top of what you already held."))
            }
        }
    }

    private func operationRow(_ view: HoldingOperationView) -> some View {
        let day = RecurringDayText.full(view.operation.date)
        return entryRow(
            title: day,
            amount: (view.operation.operationKind == .sell ? "\u{2212}" : "") + LedgerMoney.bare(view.amount),
            detail: HoldingText.detail(view),
            edit: { commands.send(.holdingSheet(.operation(holding.id, view.id))) },
            remove: { await store.removeHoldingOperation(view, of: holding) },
            removeLabel: String(localized: "Remove \(HoldingText.kind(view.operation.operationKind).lowercased())")
        )
    }

    private var openingRow: some View {
        entryRow(
            title: String(localized: "Already held"),
            amount: holding.details.invested.map(LedgerMoney.bare) ?? TransactionRow.placeholder,
            detail: ExactNumber.shown(holding.details.quantity),
            edit: { commands.send(.holdingSheet(.opening(holding.id))) },
            // With nothing else, taking it away would leave an empty
            // investment: that is Elimina.
            remove: holding.operations.isEmpty ? nil : {
                await store.updateHoldingOpening(HoldingPatch(quantity: "0", invested: .some(nil)), of: holding)
            },
            removeLabel: String(localized: "Remove what was already held")
        )
        .help(WealthHint.opening)
    }

    /// Two lines: the day with the amount, and the rest under it.
    private func entryRow(
        title: String,
        amount: String,
        detail: String,
        edit: @escaping () -> Void,
        remove: (@MainActor () async -> Bool)?,
        removeLabel: String
    ) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).foregroundStyle(Ink.text)
                    Spacer(minLength: 4)
                    Text(amount).foregroundStyle(Ink.text)
                }
                Text(detail)
                    .font(Face.ui(11.5))
                    .foregroundStyle(Ink.text3)
                    .help(detail)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            if editable {
                SetupIconButton(
                    symbol: "pencil", help: String(localized: "Edit\u{2026}"), label: String(localized: "Edit\u{2026}"), action: edit
                )
                if let remove {
                    RemoveIconButton(label: removeLabel) { $working.run { _ = await remove() } }
                }
            }
        }
        .disabled(working)
        .font(Face.row)
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { DashedRule() }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Pieces

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Face.ui(11.5))
            .foregroundStyle(Ink.text3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func plusButton(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
                Text(title)
            }
        }
        .buttonStyle(.chrome(.ghost, small: true))
        .padding(.leading, -8)
        .disabled(working)
        .explained(hint)
    }
}
