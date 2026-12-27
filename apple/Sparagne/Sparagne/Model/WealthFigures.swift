import Foundation
import SparagneCore

/// The Patrimonio's three cards and its status line, as of today: what the
/// wallets hold, what the homes are worth, what the loans still owe, and
/// the net worth.
///
/// Today's figures whatever the month on screen. With the core's summary
/// and a PERSONA, the person's: their rows' liquidity, and the homes and
/// loans at their owner shares (`WealthSummary`).
struct WealthFigures: Equatable, Sendable {
    /// An active wallet and its balance, for the Liquidità card's caption.
    struct Wallet: Equatable, Sendable {
        let name: String
        let balance: Int64
    }

    /// The active wallets, archived ones left out, in the vault's order.
    let wallets: [Wallet]
    /// What the active wallets hold together.
    let liquidity: Int64
    /// What the active loans still owe after today's installments.
    let debt: Int64
    /// The loans still being repaid: not archived, with some debt left.
    let activeLoans: Int
    /// What the active loans' next installments add up to, fees included:
    /// what the loans take out of the wallets in a month.
    let monthlyInstallments: Int64
    /// The homes counted today at their deed price; 0 without a summary.
    var assetsValue: Int64 = 0
    /// What the investments are worth; 0 without a summary.
    var investments: Int64 = 0

    /// Liquidità + case + investimenti − debito: below zero while the loans owe more than
    /// the wallets, the homes and the investments are worth.
    var netWorth: Int64 { liquidity + assetsValue + investments - debt }

    /// The figures of `wallets` and `loans`; `overview` is the core's, which
    /// covers the loans not archived. A loan archived, or not in the
    /// overview, counts for nothing: archiving is how a loan leaves the
    /// figures.
    ///
    /// With `summary`, the homes count. With `person` too, and the summary
    /// listing them, the figures are theirs: their liquidity, homes and debt
    /// (`PersonWealth.totals`), and of the same loans their parts and the
    /// parts of the next installments. The wallets' caption stays the
    /// household's. A person the summary does not list gets the household.
    static func build(
        wallets: [WalletView],
        loans: [LoanView],
        overview: [LoanOverview],
        summary: WealthSummary? = nil,
        person: String? = nil
    ) -> WealthFigures {
        let active = wallets.filter { !$0.archived }
        let running = Set(loans.filter { !$0.archived }.map(\.id))
        let owing = overview.filter { running.contains($0.loanId) && $0.residual > 0 }
        let caption = active.map { Wallet(name: $0.name, balance: $0.balance) }
        if let person, let wealth = summary?.people.first(where: { $0.person == person }) {
            let owingIds = Set(owing.map(\.loanId))
            let parts = wealth.loans.filter { owingIds.contains($0.loanId) && $0.residualPart > 0 }
            return WealthFigures(
                wallets: caption,
                liquidity: wealth.totals.liquidity,
                debt: wealth.totals.debt,
                activeLoans: parts.count,
                monthlyInstallments: parts.reduce(0) { $0 + ($1.nextPaymentPart ?? 0) },
                assetsValue: wealth.totals.assetsValue,
                investments: wealth.totals.investments
            )
        }
        return WealthFigures(
            wallets: caption,
            liquidity: active.reduce(0) { $0 + $1.balance },
            debt: owing.reduce(0) { $0 + $1.residual },
            activeLoans: owing.count,
            monthlyInstallments: owing.reduce(0) { $0 + ($1.nextPayment ?? 0) },
            assetsValue: summary?.household.assetsValue ?? 0,
            investments: summary?.household.investments ?? 0
        )
    }
}
