import Foundation
import SparagneCore

/// The note after deleted rows came back that a loan had counted as recorded
/// installments.
///
/// The core has no un-void: a row comes back under a new id, while the period
/// it was recorded for keeps naming the deleted one. The loan counts only the
/// periods whose own row is live (`registered` in `core/src/engine/loan.rs`),
/// and a period decided once never falls due again, so nothing the user does
/// makes the row count. The debt is not touched: it goes by the due dates.
struct RestoredInstallment: Identifiable, Equatable, Sendable, UndoCountdown {
    let id = UUID()
    let vaultId: Uuid
    /// The rows as they came back.
    let rows: Set<Uuid>
    /// The loans that no longer count them, by name.
    let loans: [String]
    let startedAt: Date
    let duration: Duration

    var text: String {
        let names = loans.map { "\u{00AB}\($0)\u{00BB}" }.formatted(.list(type: .and))
        return String(localized: "Back in the Ledger, but not among the recorded installments of \(names): the link to the recurring period is lost, and that period cannot be recorded again. The remaining debt does not change.")
    }

    /// The names of the `loans` one of whose payers recorded a row of
    /// `deleted`, in the loans' order. `runs` are the payers' decided
    /// periods, by template. Not an archived loan, which counts nothing.
    static func loans(counting deleted: Set<Uuid>, among loans: [LoanView], runs: [Uuid: [RecurringRunView]]) -> [String] {
        loans.filter { loan in
            !loan.archived && loan.payers.contains { payer in
                (runs[payer.recurringId] ?? []).contains { run in
                    run.transactionId.map(deleted.contains) ?? false
                }
            }
        }
        .map(\.name)
    }
}

extension AppStore {
    /// Longer than the other toasts: it is a sentence to read.
    static let restoredInstallmentDuration: Duration = .seconds(15)

    /// Puts up the note when one of the `deleted` rows, now back as `rows`,
    /// was an installment a loan counted. A read that fails says nothing: the
    /// rows are back either way.
    func noticeRestoredInstallments(_ deleted: Set<Uuid>, as rows: Set<Uuid>, in vaultId: Uuid) async {
        let payers = Set(loans.filter { !$0.archived }.flatMap(\.payers).map(\.recurringId))
        guard !payers.isEmpty else { return }
        let runs = await quietly("the installments recorded") {
            try await core.read { core in
                try Dictionary(uniqueKeysWithValues: payers.map { ($0, try core.recurringRuns(vaultId: vaultId, recurringId: $0)) })
            }
        }
        guard let runs, vaultId == currentVault?.id else { return }
        let names = RestoredInstallment.loans(counting: deleted, among: loans, runs: runs)
        guard !names.isEmpty else { return }
        restoredInstallment = RestoredInstallment(
            vaultId: vaultId,
            rows: rows,
            loans: names,
            startedAt: Date(),
            duration: Self.restoredInstallmentDuration
        )
    }

    /// The note's window elapsed, or it was closed.
    func dismissRestoredInstallment(_ id: UUID) {
        if restoredInstallment?.id == id { restoredInstallment = nil }
    }

    /// The note goes with the rows it is about, once they are deleted again.
    func forgetRestoredInstallment(of rows: Set<Uuid>) {
        if let notice = restoredInstallment, !notice.rows.isDisjoint(with: rows) { restoredInstallment = nil }
    }
}
