import SparagneCore

/// What the Patrimonio's inspector shows: a loan or an investment.
enum WealthSelection: Equatable {
    case loan(Uuid)
    case holding(Uuid)

    /// `picked` while the tables still show it, else the first loan, or
    /// without loans the first investment; `nil` with neither.
    init?(picked: Uuid?, loans: [Uuid], holdings: [Uuid]) {
        if let picked, loans.contains(picked) {
            self = .loan(picked)
        } else if let picked, holdings.contains(picked) {
            self = .holding(picked)
        } else if let first = loans.first {
            self = .loan(first)
        } else if let first = holdings.first {
            self = .holding(first)
        } else {
            return nil
        }
    }

    var loanId: Uuid? {
        if case .loan(let id) = self { id } else { nil }
    }

    var holdingId: Uuid? {
        if case .holding(let id) = self { id } else { nil }
    }
}
