import SwiftUI
import SparagneCore

/// «Chi paga le rate» in the loan sheet: one row per payer template with its
/// part (a percentage, a fixed amount or what the others leave), and the part
/// of the next installment beside it. Payers are who records how much, not
/// who owns the loan: that is «Intestato a».
struct PayersField: View {
    let store: AppStore
    @Binding var draft: PayersDraft
    /// The next installment the parts preview splits; `nil` while the terms
    /// make none.
    let installment: Int64?
    /// The loan being edited, whose own templates stay offered; `nil` for a
    /// new one.
    var loan: LoanView?

    /// The core takes at most eight payers.
    static let maxPayers = 8

    private var templates: [RecurringView] { store.linkableRecurring(for: loan) }

    var body: some View {
        let parts = installment.map { draft.parts(of: $0) } ?? draft.rows.map { _ in nil }
        VStack(alignment: .leading, spacing: 6) {
            Text(draft.rows.isEmpty
                ? String(localized: "Nobody records the installments: they are yours to record.")
                : String(localized: "Each recurring entry records its part of every installment: a payer that is alone pays all of it, and percentages with no \u{00AB}the rest\u{00BB} must add up to 100."))
                .font(Face.ui(11.5))
                .foregroundStyle(Ink.text3)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(draft.rows.enumerated()), id: \.element.id) { index, row in
                payerRow(index: index, row: row, part: parts.indices.contains(index) ? parts[index] : nil)
            }
            HStack(spacing: 10) {
                if draft.rows.count < Self.maxPayers, !free(except: nil).isEmpty {
                    Button {
                        add()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(String(localized: "Add who pays"))
                        }
                    }
                    .buttonStyle(.chrome(.ghost, small: true))
                    .padding(.leading, -8)
                }
                Spacer(minLength: 4)
                if let installment, !draft.rows.isEmpty {
                    Text(String(localized: "installment \(LedgerMoney.bare(installment))"))
                        .font(Face.ui(11.5))
                        .foregroundStyle(Ink.text3)
                }
            }
            if let error = Self.problem(draft) {
                Text(error.message)
                    .font(Face.ui(11.5))
                    .foregroundStyle(Ink.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - A payer

    private func payerRow(index: Int, row: PayersDraft.Row, part: Int64?) -> some View {
        HStack(spacing: 8) {
            FormMenu(label: String(localized: "Recurring entry of payer \(index + 1)"), value: title(row.recurringId)) {
                ForEach(free(except: row.recurringId), id: \.id) { template in
                    Button(title(template.id)) { draft.rows[index].recurringId = template.id }
                }
            }
            .frame(width: Metrics.scaled(250))
            SegmentedStrip(
                options: [PayersDraft.PartKind.share, .fixed, .rest],
                selection: Binding(
                    get: { draft.rows.indices.contains(index) ? draft.rows[index].kind : .rest },
                    set: { kind in
                        guard draft.rows.indices.contains(index) else { return }
                        draft.rows[index].kind = kind
                        if kind == .rest { draft.rows[index].text = "" }
                    }
                ),
                label: Self.kindLabel,
                name: String(localized: "Part of payer \(index + 1)"),
                fixed: true,
                explain: Self.kindMeaning
            )
            if row.kind == .rest {
                Spacer().frame(width: Metrics.scaled(96))
            } else {
                UnitField(
                    label: String(localized: "Part of payer \(index + 1)"),
                    text: Binding(
                        get: { draft.rows.indices.contains(index) ? draft.rows[index].text : "" },
                        set: { if draft.rows.indices.contains(index) { draft.rows[index].text = $0 } }
                    ),
                    unit: row.kind == .share ? "%" : "\u{20AC}"
                )
                .frame(width: Metrics.scaled(96))
            }
            Text(part.map(LedgerMoney.bare) ?? TransactionRow.placeholder)
                .font(Face.ui(12.5, .semibold))
                .foregroundStyle(part == nil ? Ink.text3 : Ink.text)
                .frame(width: Metrics.scaled(80), alignment: .trailing)
                .help(String(localized: "Their part of the next installment"))
            SetupIconButton(
                symbol: "xmark",
                help: String(localized: "Remove payer"),
                label: String(localized: "Remove payer \(index + 1)"),
                symbolSize: 9,
                symbolWeight: .semibold
            ) {
                if draft.rows.indices.contains(index) { draft.rows.remove(at: index) }
            }
        }
    }

    /// «Mutuo · elisa · giorno 5».
    private func title(_ id: Uuid?) -> String {
        guard let id, let template = store.recurringTemplates.first(where: { $0.id == id }) else {
            return String(localized: "Choose\u{2026}")
        }
        var parts = [RecurringTitle.of(template)]
        if !template.owner.isEmpty { parts.append(template.owner) }
        if case .monthly(let day) = template.schedule.frequency {
            parts.append(String(localized: "day \(Int(day))"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The linkable templates on no other row; `keeping` stays offered on
    /// its own.
    private func free(except keeping: Uuid?) -> [RecurringView] {
        let taken = Set(draft.rows.compactMap(\.recurringId))
        return templates.filter { !taken.contains($0.id) || $0.id == keeping }
    }

    /// A new row on the first free template: «il resto» while no row takes
    /// it, else a percentage to type.
    private func add() {
        let hasRest = draft.rows.contains { $0.kind == .rest }
        draft.rows.append(PayersDraft.Row(recurringId: free(except: nil).first?.id, kind: hasRest ? .share : .rest))
    }

    /// What stops the list from being saved. None is no payer; one is the
    /// old link, the whole installment on its template, so it needs only a
    /// template; several are the draft's rules.
    static func problem(_ draft: PayersDraft) -> PayersDraftError? {
        switch draft.rows.count {
        case 0:
            return nil
        case 1:
            return draft.rows[0].recurringId == nil ? .template : nil
        default:
            if case .failure(let error) = draft.payers() { return error }
            return nil
        }
    }

    // MARK: - Words

    static func kindMeaning(_ kind: PayersDraft.PartKind) -> String? {
        switch kind {
        case .share: String(localized: "A percentage of every installment")
        case .fixed: String(localized: "The same amount every month, whatever the installment is")
        case .rest: String(localized: "What the others leave: beside fixed parts, only this one moves when the rate changes")
        }
    }

    static func kindLabel(_ kind: PayersDraft.PartKind) -> String {
        switch kind {
        case .share: "%"
        case .fixed: String(localized: "payer.fixed", defaultValue: "fixed")
        case .rest: String(localized: "payer.rest", defaultValue: "the rest")
        }
    }
}
