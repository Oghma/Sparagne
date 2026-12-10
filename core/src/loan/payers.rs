//! How one installment splits among a loan's payers: see [`PayerPart`] for
//! the rules.

use super::{LoanPayer, PayerPart};

/// Each payer's part of `due`, in the payers' order.
///
/// Placeholder: only the list the old link gives (one payer) is split
/// right, the whole installment to it; any longer list gives the whole
/// installment to its `Rest`, or to its first payer without one.
#[must_use]
pub(crate) fn parts(due: i64, payers: &[LoanPayer]) -> Vec<i64> {
    let taker = payers
        .iter()
        .position(|payer| payer.part == PayerPart::Rest)
        .unwrap_or(0);
    (0..payers.len())
        .map(|index| if index == taker { due } else { 0 })
        .collect()
}
