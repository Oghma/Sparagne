import SwiftUI
import SparagneCore

/// "Da confermare": every period waiting for a decision, oldest first, with Salta and Registra.
struct DueRecurringCard: View {
    let store: AppStore
    let today: NaiveDate

    /// A command in flight. The buttons wait for it: a double click would
    /// record the same period twice, and the core would refuse the second.
    @State private var working = false

    var body: some View {
        let periods = store.duePeriods
        let names = store.names
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(title: String(localized: "To confirm"), count: periods.isEmpty ? nil : periods.count) {
                if store.canWrite, !periods.isEmpty {
                    Button(String(localized: "Record all")) {
                        $working.run { await store.executeAllDueRecurring() }
                    }
                    .buttonStyle(.chrome(.primary, small: true))
                    .disabled(working)
                    .explained(String(localized: "Records every period listed here, each dated the day it fell due"))
                }
            }
            if periods.isEmpty {
                Text(String(localized: "Nothing to confirm"))
                    .font(Face.row)
                    .foregroundStyle(Ink.text3)
                    .padding(.bottom, 2)
            } else {
                ForEach(Array(periods.enumerated()), id: \.element.id) { index, period in
                    if index > 0 { Hairline() }
                    row(period, names: names)
                }
            }
        }
        .headedCard()
    }

    private func row(_ period: DuePeriod, names: NameBook) -> some View {
        let template = period.template
        let amount = RecurringAmount.text(template, amount: store.amount(of: period))
        return HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Ink.accent)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(RecurringDayText.weekday(period.date))
                    .foregroundStyle(Ink.text)
                Text(CountText.daysAgo(NaiveDay.days(from: period.date, to: today) ?? 0))
                    .font(Face.footnote)
                    .foregroundStyle(Ink.text3)
            }
            .frame(width: Metrics.scaled(84), alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(RecurringTitle.of(template))
                    .foregroundStyle(Ink.text)
                Text(DueRecurringText.detail(template, names: names))
                    .font(Face.footnote)
                    .foregroundStyle(Ink.text3)
            }
            .lineLimit(1)
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            // What Registra records: a loan's installment for that date, or
            // the template's amount.
            Text(amount)
                .fontWeight(.semibold)
                .foregroundStyle(RecurringAmount.color(template))
                .frame(width: Metrics.scaled(100), alignment: .trailing)
                .accessibilityLabel("\(amount), \(template.kind.lowercaseTitle)")
            if store.canWrite {
                let ownerLeft = store.ownerHasLeft(template)
                HStack(spacing: 6) {
                    Button(String(localized: "Skip")) {
                        $working.run { await store.perform(.skipRecurring(recurringId: template.id, periodDate: period.date)) }
                    }
                    .buttonStyle(.chrome(.ghost, small: true))
                    .explained(ControlHint.skipPeriod)
                    // An owner who left the vault: skipping is all that can
                    // be done until the template has another one.
                    Button(String(localized: "Record")) {
                        $working.run { await store.executeRecurring(template.id, periodDate: period.date) }
                    }
                    .buttonStyle(AccentOutlineButtonStyle())
                    .disabled(ownerLeft)
                    .explained(ownerLeft ? AppStore.ownerLeftExplanation : ControlHint.recordPeriod)
                }
                .disabled(working)
            }
        }
        .font(Face.ui(12.5))
        .padding(.vertical, 3)
        .frame(minHeight: 36)
        .accessibilityElement(children: .contain)
    }
}
