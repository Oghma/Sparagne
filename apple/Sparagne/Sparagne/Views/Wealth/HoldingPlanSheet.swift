import SwiftUI
import SparagneCore

/// «Piano di accumulo»: how much the broker buys each month, on which day and
/// from when. It only says what to expect: each installment then waits to be
/// confirmed (`InstallmentsSheet`).
struct HoldingPlanSheet: View {
    let store: AppStore
    let holding: HoldingView

    @Environment(\.dismiss) private var dismiss
    @State private var draft: HoldingPlanDraft
    @State private var working = false

    init(store: AppStore, holding: HoldingView) {
        self.store = store
        self.holding = holding
        _draft = State(initialValue: holding.plan.map { HoldingPlanDraft($0) } ?? HoldingPlanDraft())
    }

    var body: some View {
        let backlog = draft.backlog(of: holding)
        let waiting = store.installments(of: holding.id)?.due.count ?? 0
        FormSheet(
            String(localized: "Savings plan"),
            subtitle: String(localized: "\(holding.details.name). The broker buys, not Sparagne: on its day each installment waits here for the quantity it bought."),
            width: 560
        ) {
            FormGroup {
                FormRow(String(localized: "Installment")) {
                    UnitField(label: String(localized: "Installment"), text: $draft.amount, unit: "\u{20AC}")
                        .frame(width: Metrics.scaled(160))
                }
                FormRow(String(localized: "Every month"), help: WealthHint.planDay) {
                    HStack(spacing: 6) {
                        Text(String(localized: "on day")).foregroundStyle(Ink.text2)
                        MiniNumberField(
                            label: String(localized: "Day of the month"), value: $draft.day, help: WealthHint.planDay
                        )
                    }
                    .font(Face.ui(13))
                }
                FormRow(String(localized: "Starts"), help: WealthHint.planStart) {
                    DayField(label: String(localized: "Starts"), day: $draft.start).frame(width: Metrics.scaled(200))
                }
                // Only what is new: the ones that wait already are known.
                if backlog > waiting {
                    FormNote(
                        HoldingText.backlog(backlog),
                        tone: .warning,
                        detail: String(localized: "Skip the ones already in the quantity you typed, or they count twice.")
                    )
                }
                FormRow(String(localized: "Ends")) {
                    HStack(spacing: 10) {
                        FormSwitch(label: String(localized: "Ends"), isOn: draft.hasEnd) { draft.hasEnd = $0 }
                        if draft.hasEnd {
                            DayField(label: String(localized: "Last day"), day: $draft.end).frame(width: Metrics.scaled(200))
                        }
                    }
                }
            }
        } footer: {
            FormFooterNote(draft.problem(currency: store.currency))
            FormCancelButton { dismiss() }
                .disabled(working)
            FormPrimaryButton(title: String(localized: "Save")) { submit() }
                .disabled(draft.problem(currency: store.currency) != nil || working)
        }
    }

    private func submit() {
        guard !working, case .success(let plan) = draft.plan(currency: store.currency) else { return }
        $working.run {
            if await store.setHoldingPlan(plan, of: holding) { dismiss() }
        }
    }
}

/// «Rate da confermare»: every installment that waits, each with the quantity
/// its amount bought at the price of its day, to put right and confirm in one
/// go, or to skip.
struct InstallmentsSheet: View {
    let store: AppStore
    let holding: HoldingView

    @Environment(\.dismiss) private var dismiss
    @State private var review: InstallmentReview
    @State private var working = false
    @State private var today = CoreDate.day(Date())

    init(store: AppStore, holding: HoldingView, installments: HoldingInstallments) {
        self.store = store
        self.holding = holding
        _review = State(initialValue: InstallmentReview(holding, installments))
    }

    private static let dayWidth: CGFloat = 170
    private static let amountWidth: CGFloat = 110
    private static let quantityWidth: CGFloat = 130

    var body: some View {
        FormSheet(
            String(localized: "Installments to confirm"),
            subtitle: String(localized: "\(holding.details.name). Each becomes a purchase of its day; nothing is written in the Ledger."),
            width: 620
        ) {
            VStack(spacing: 0) {
                header
                if review.lines.count > 6 {
                    ScrollView { lines }.frame(height: Metrics.scaled(300))
                } else {
                    lines
                }
            }
            FormNote(review.note, tone: review.lookup == .failed ? .warning : .plain, indented: false)
            if let hint = review.askHint {
                Button(String(localized: "Ask for the price")) {
                    Task { await look(isAsked: true) }
                }
                .buttonStyle(.chrome(.bordered, small: true))
                .explained(hint)
            }
        } footer: {
            FormFooterNote(review.problem)
            Button(String(localized: "Skip")) { skip() }
                .buttonStyle(.chrome(.bordered))
                .disabled(review.picked.isEmpty || working)
                .explained(String(localized: "The broker did not make the ones picked: they wait no more"))
            FormCancelButton { dismiss() }
                .disabled(working)
            FormPrimaryButton(title: String(localized: "Confirm")) { confirm() }
                .disabled(review.problem != nil || working)
        }
        .task { await look(isAsked: false) }
    }

    private func look(isAsked: Bool) async {
        await review.look(
            on: store.holdingPrices.sources,
            isAutomatic: AppPreferences.shared.updatesHoldingPrices,
            isAsked: isAsked,
            today: today
        )
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(String(localized: "Day")).frame(width: Metrics.scaled(Self.dayWidth), alignment: .leading)
            Text(String(localized: "Amount")).frame(width: Metrics.scaled(Self.amountWidth), alignment: .trailing)
            Text(String(localized: "Quantity")).frame(width: Metrics.scaled(Self.quantityWidth), alignment: .trailing)
            Spacer(minLength: 0)
        }
        .font(Face.label)
        .foregroundStyle(Ink.text3)
        .padding(.bottom, 4)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityHidden(true)
    }

    private var lines: some View {
        VStack(spacing: 0) {
            ForEach($review.lines) { $line in
                InstallmentLine(line: $line, day: HoldingText.day(line.date, today: today), widths: (
                    Metrics.scaled(Self.dayWidth), Metrics.scaled(Self.amountWidth), Metrics.scaled(Self.quantityWidth)
                ))
            }
        }
        .disabled(working)
    }

    private func confirm() {
        guard !working, case .success(let made) = review.operations() else { return }
        $working.run {
            if await store.confirmInstallments(made, of: holding) { dismiss() }
        }
    }

    private func skip() {
        guard !working else { return }
        let dates = review.picked.map(\.date)
        $working.run {
            if await store.skipInstallments(dates, of: holding) { dismiss() }
        }
    }
}

/// One installment of the review: whether it was made, its amount and the
/// quantity, with the price that gave it beside them.
private struct InstallmentLine: View {
    @Binding var line: InstallmentReview.Line
    let day: String
    let widths: (day: CGFloat, amount: CGFloat, quantity: CGFloat)

    var body: some View {
        HStack(spacing: 10) {
            WealthCheckbox(label: day, isOn: $line.isPicked)
                .lineLimit(1)
                .frame(width: widths.day, alignment: .leading)
            UnitField(label: String(localized: "Amount, \(day)"), text: $line.amount, unit: "\u{20AC}")
                .frame(width: widths.amount)
                .disabled(!line.isPicked)
            UnitField(label: String(localized: "Quantity, \(day)"), text: $line.quantity)
                .frame(width: widths.quantity)
                .disabled(!line.isPicked)
            Text(line.priceNote ?? "")
                .font(Face.ui(11.5))
                .foregroundStyle(line.isLater ? Ink.warning : Ink.text3)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .opacity(line.isPicked ? 1 : 0.6)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rowLine).frame(height: 1) }
    }
}
