import SwiftUI
import SparagneCore

/// «Chi paga le rate» in the loan sheet: one row per payer template with its
/// part, and the part of the next installment beside it.
///
/// Placeholder: the rows are not drawn yet.
struct PayersField: View {
    let store: AppStore
    @Binding var draft: PayersDraft
    /// The next installment the parts preview splits; `nil` while the terms
    /// make none.
    let installment: Int64?

    var body: some View {
        EmptyView()
    }
}
