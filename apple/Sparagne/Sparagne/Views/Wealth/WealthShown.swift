import Foundation
import SparagneCore

/// What the Patrimonio shows of the core's summary: the household's figures,
/// or with a PERSONA picked that person's, with each house and loan at their
/// deed share. `totals` is `nil` until the store has a summary, and the cards
/// then fall back to the wallets and the loans' overview.
struct WealthShown: Equatable, Sendable {
    /// The person the figures are of; `nil` for the household.
    let person: String?
    let totals: WealthTotals?
    /// The household's figures, for the «insieme» under a person's cards.
    let household: WealthTotals?
    /// Value, debt and equity of each counted house, whole.
    let houses: [Uuid: HouseOverview]
    /// The person's part of each house they own a share of; empty for the
    /// household.
    let houseParts: [Uuid: PersonPart]
    /// The person's part of each active loan they owe a share of; empty for
    /// the household.
    let loanParts: [Uuid: PersonLoanPart]
    /// The person's part of each investment counted; empty for the household.
    var holdingParts: [PersonHoldingPart] = []

    /// A person the summary does not list owns nothing and has no rows: the
    /// household is shown instead.
    static func pick(_ summary: WealthSummary?, person: String?) -> WealthShown {
        let houses = Dictionary(
            (summary?.houses ?? []).map { ($0.assetId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard let summary, let person, let wealth = summary.people.first(where: { $0.person == person }) else {
            return WealthShown(
                person: nil,
                totals: summary?.household,
                household: summary?.household,
                houses: houses,
                houseParts: [:],
                loanParts: [:]
            )
        }
        return WealthShown(
            person: person,
            totals: wealth.totals,
            household: summary.household,
            houses: houses,
            houseParts: Dictionary(wealth.houses.map { ($0.assetId, $0) }, uniquingKeysWith: { first, _ in first }),
            loanParts: Dictionary(wealth.loans.map { ($0.loanId, $0) }, uniquingKeysWith: { first, _ in first }),
            holdingParts: wealth.holdings
        )
    }

    /// The figures are one person's.
    var isPerson: Bool { person != nil }

    /// A money line of a house.
    enum HouseLine { case value, debt, equity }

    /// The person's part of a house's `line` as the core counts it
    /// (`houseParts`), not split again here: the debt part is the sum of
    /// the loans' parts and the equity the value part less it, which a split
    /// of the whole debt or equity can miss by a cent. `nil` for the
    /// household, or a house the person owns none of.
    func housePart(_ assetId: Uuid, _ line: HouseLine) -> Int64? {
        guard let part = houseParts[assetId] else { return nil }
        switch line {
        case .value: return part.valuePart
        case .debt: return part.debtPart
        case .equity: return part.equityPart
        }
    }
}

/// Owner lists as the Patrimonio writes them, and one person's part of an
/// amount the way the core splits it.
enum OwnersText {
    /// `5_000` → «50%», `3_333` → «33,33%».
    static func percent(_ bp: UInt32) -> String {
        let whole = bp / 100
        let cents = bp % 100
        guard cents != 0 else { return "\(whole)%" }
        let decimals = cents % 10 == 0 ? "\(cents / 10)" : String(format: "%02d", cents)
        return "\(whole)\(Locale.autoupdatingCurrent.decimalSeparator ?? ",")\(decimals)%"
    }

    /// «matteo 50% · elisa 50%»; a dash for none.
    static func list(_ owners: [OwnerShare]) -> String {
        guard !owners.isEmpty else { return TransactionRow.placeholder }
        return owners.map { "\($0.person) \(percent($0.shareBp))" }.joined(separator: " \u{00B7} ")
    }

    /// `person`'s part of `amount` among `owners`: largest remainder on
    /// `amount × bp / 10.000`, ties to the person that sorts first, as the
    /// core splits it, so the parts of every owner add up to `amount`.
    /// `nil` when `person` is not among them.
    static func part(of amount: Int64, owners: [OwnerShare], person: String) -> Int64? {
        guard owners.contains(where: { $0.person == person }) else { return nil }
        let total = Int64(owners.reduce(0) { $0 + Int($1.shareBp) })
        guard total > 0 else { return nil }
        let negative = amount < 0
        let whole = negative ? -amount : amount
        var floors: [(person: String, part: Int64, remainder: Int64)] = owners.map { owner in
            let product = whole.multipliedFullWidth(by: Int64(owner.shareBp))
            let (quotient, remainder) = total.dividingFullWidth(product)
            return (owner.person, quotient, remainder)
        }
        var left = whole - floors.reduce(0) { $0 + $1.part }
        let order = floors.indices.sorted { lhs, rhs in
            if floors[lhs].remainder != floors[rhs].remainder { return floors[lhs].remainder > floors[rhs].remainder }
            return floors[lhs].person.lowercased() < floors[rhs].person.lowercased()
        }
        for index in order where left > 0 {
            floors[index].part += 1
            left -= 1
        }
        let mine = floors.first { $0.person == person }?.part ?? 0
        return negative ? -mine : mine
    }

    /// `person`'s share in basis points, if they are among `owners`.
    static func share(of person: String, in owners: [OwnerShare]) -> UInt32? {
        owners.first { $0.person == person }?.shareBp
    }
}
