import SparagneCore

// The loan's single linked template and its registered count as the app read
// them before a loan had several payers: the first payer, and the months
// every payer recorded. Kept only while the screens and the store move to
// `payers` and `registeredMonths`; delete this file once nothing reads them.

extension LoanView {
    /// The first payer's template, if any.
    var recurringId: Uuid? { payers.first?.recurringId }
}

extension LoanOverview {
    /// The months every payer recorded; `nil` without payers.
    var registeredCount: UInt32? { registeredMonths }
}
