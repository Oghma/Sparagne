//! How one installment splits among a loan's payers, and what a list of
//! payers must be: see [`PayerPart`] and [`LoanPayer`] for the rules.

use std::collections::HashSet;

use super::{LoanPayer, MAX_LOAN_AMOUNT, MAX_PAYERS, PayerPart};
use crate::{DomainError, Result, asset::FULL_SHARE_BP};

/// Each payer's part of `due`, in the payers' order: the fixed parts in
/// order, each taking at most what is left; the shares of what they leave,
/// rounded down; the rest whatever is left after them. Without a rest the
/// cents the rounding leaves go one each to the largest remainders, ties to
/// the earlier payer. The parts are never negative and sum to `due` (a
/// negative `due` counts as 0) for every list [`check`] accepts.
#[must_use]
pub(crate) fn parts(due: i64, payers: &[LoanPayer]) -> Vec<i64> {
    let mut out = vec![0_i64; payers.len()];
    let mut left = due.max(0);
    for (index, payer) in payers.iter().enumerate() {
        if let PayerPart::Fixed { amount } = payer.part {
            let take = amount.clamp(0, left);
            out[index] = take;
            left -= take;
        }
    }
    let after_fixed = i128::from(left);
    let mut remainders = Vec::new();
    for (index, payer) in payers.iter().enumerate() {
        if let PayerPart::Share { bp } = payer.part {
            let exact = after_fixed * i128::from(bp);
            let whole = exact / i128::from(FULL_SHARE_BP);
            // At most `after_fixed`, so it fits.
            let whole = i64::try_from(whole).unwrap_or(0);
            out[index] = whole;
            left = left.saturating_sub(whole).max(0);
            remainders.push((exact % i128::from(FULL_SHARE_BP), index));
        }
    }
    if let Some(rest) = payers
        .iter()
        .position(|payer| payer.part == PayerPart::Rest)
    {
        out[rest] = left;
        return out;
    }
    // Largest remainder first, the earlier payer first on a tie.
    remainders.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
    let takers: Vec<usize> = if remainders.is_empty() {
        // Only fixed parts: a list `check` refuses. The last payer takes
        // the cents so that the parts still sum to the installment.
        payers.len().checked_sub(1).into_iter().collect()
    } else {
        remainders.iter().map(|&(_, index)| index).collect()
    };
    let mut turn = takers.iter().cycle();
    while left > 0 {
        let Some(&index) = turn.next() else { break };
        out[index] += 1;
        left -= 1;
    }
    out
}

/// Whether the fixed parts add up to more than `due`: then they are cut to
/// it and the payers after them get 0.
#[must_use]
pub(crate) fn fixed_above(due: i64, payers: &[LoanPayer]) -> bool {
    let fixed = payers.iter().fold(0_i64, |sum, payer| match payer.part {
        PayerPart::Fixed { amount } => sum.saturating_add(amount),
        PayerPart::Share { .. } | PayerPart::Rest => sum,
    });
    fixed > due
}

/// The list on its own, as [`LoanPayer`] says: at most [`MAX_PAYERS`],
/// each template once, at most one rest, every fixed amount in
/// `1..=MAX_LOAN_AMOUNT` and every share at least one basis point; with a
/// rest the shares sum to less than 100%, without one the list has shares
/// only, summing to exactly 100%. An empty list is valid. The templates
/// themselves are checked against the vault by the engine.
pub(crate) fn check(payers: &[LoanPayer]) -> Result<()> {
    if payers.len() > MAX_PAYERS {
        return Err(DomainError::invalid_command(format!(
            "a loan has at most {MAX_PAYERS} payers"
        )));
    }
    let mut seen = HashSet::new();
    if !payers.iter().all(|payer| seen.insert(payer.recurring_id)) {
        return Err(DomainError::invalid_command("a recurring pays a loan once"));
    }
    let mut rests = 0_usize;
    let mut fixed = false;
    let mut shares = 0_u32;
    for payer in payers {
        match payer.part {
            PayerPart::Rest => rests += 1,
            PayerPart::Fixed { amount } => {
                if amount <= 0 || amount > MAX_LOAN_AMOUNT {
                    return Err(DomainError::InvalidAmount(format!(
                        "a fixed part must be 1..={MAX_LOAN_AMOUNT}"
                    )));
                }
                fixed = true;
            }
            PayerPart::Share { bp } => {
                if !(1..=FULL_SHARE_BP).contains(&bp) {
                    return Err(DomainError::invalid_command(format!(
                        "a share must be 1..={FULL_SHARE_BP}"
                    )));
                }
                shares += bp;
            }
        }
    }
    match rests {
        _ if payers.is_empty() => Ok(()),
        0 if fixed => Err(DomainError::invalid_command(
            "fixed parts need a payer taking the rest",
        )),
        0 if shares != FULL_SHARE_BP => Err(DomainError::invalid_command(format!(
            "the shares must sum to {FULL_SHARE_BP} without a payer taking the rest"
        ))),
        0 => Ok(()),
        1 if shares >= FULL_SHARE_BP => Err(DomainError::invalid_command(format!(
            "with a payer taking the rest the shares must sum to less than {FULL_SHARE_BP}"
        ))),
        1 => Ok(()),
        _ => Err(DomainError::invalid_command(
            "only one payer takes the rest",
        )),
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use uuid::Uuid;

    use super::*;

    fn payer(n: u128, part: PayerPart) -> LoanPayer {
        LoanPayer {
            recurring_id: Uuid::from_u128(n),
            part,
        }
    }

    fn share(n: u128, bp: u32) -> LoanPayer {
        payer(n, PayerPart::Share { bp })
    }

    fn fixed(n: u128, amount: i64) -> LoanPayer {
        payer(n, PayerPart::Fixed { amount })
    }

    fn rest(n: u128) -> LoanPayer {
        payer(n, PayerPart::Rest)
    }

    #[test]
    fn a_fixed_part_and_the_rest_split_the_real_mortgage() {
        let list = [fixed(1, 79_000), rest(2)];
        assert_eq!(parts(101_020, &list), vec![79_000, 22_020]);
        // A rate change moves only the rest.
        assert_eq!(parts(98_000, &list), vec![79_000, 19_000]);
    }

    #[test]
    fn three_thirds_give_the_cent_left_to_the_earliest_payer() {
        let list = [share(1, 3_333), share(2, 3_333), share(3, 3_334)];
        // 10_000 × 3_333 / 10_000 = 3_333 each, 3_334 for the last: exact.
        assert_eq!(parts(10_000, &list), vec![3_333, 3_333, 3_334]);
        // 100 cents: 33,33 / 33,33 / 33,34 → 33 / 33 / 33, one cent left,
        // the remainders 33 / 33 / 34: it goes to the third.
        assert_eq!(parts(100, &list), vec![33, 33, 34]);
        // Equal remainders: the earlier payers first.
        let halves = [share(1, 5_000), share(2, 5_000)];
        assert_eq!(parts(101, &halves), vec![51, 50]);
    }

    #[test]
    fn shares_with_a_rest_round_down_and_the_rest_takes_the_cents() {
        let list = [share(1, 3_333), rest(2), share(3, 3_333)];
        assert_eq!(parts(100, &list), vec![33, 34, 33]);
    }

    #[test]
    fn fixed_parts_above_the_installment_are_cut_in_order() {
        let list = [fixed(1, 600), fixed(2, 600), share(3, 5_000), rest(4)];
        assert_eq!(parts(1_000, &list), vec![600, 400, 0, 0]);
        assert!(fixed_above(1_000, &list));
        assert!(!fixed_above(1_200, &list));
        assert_eq!(parts(1_300, &list), vec![600, 600, 50, 50]);
    }

    #[test]
    fn parts_always_sum_to_the_installment() {
        let lists = [
            vec![rest(1)],
            vec![share(1, 10_000)],
            vec![fixed(1, 79_000), rest(2)],
            vec![share(1, 1), share(2, 9_999)],
            vec![share(1, 7), share(2, 13), share(3, 9_980)],
            vec![fixed(1, 3), share(2, 4_999), rest(3), fixed(4, 7)],
        ];
        for list in &lists {
            check(list).unwrap();
            for due in [0, 1, 2, 99, 100, 101, 12_345, 101_020, 9_999_999_999] {
                let split = parts(due, list);
                assert!(split.iter().all(|part| *part >= 0), "{list:?} {due}");
                assert_eq!(split.iter().sum::<i64>(), due, "{list:?} {due}");
            }
        }
    }

    #[test]
    fn the_list_rules() {
        let ok: [&[LoanPayer]; 5] = [
            &[],
            &[rest(1)],
            &[share(1, 10_000)],
            &[fixed(1, 79_000), rest(2)],
            &[share(1, 9_999), rest(2)],
        ];
        for list in ok {
            assert!(check(list).is_ok(), "{list:?}");
        }
        let refused: [&[LoanPayer]; 11] = [
            &[share(1, 9_999)],
            &[share(1, 5_000), share(2, 5_001)],
            &[fixed(1, 100), share(2, 10_000)],
            &[fixed(1, 100)],
            &[rest(1), rest(2)],
            &[share(1, 10_000), rest(2)],
            &[share(1, 0), rest(2)],
            &[fixed(1, 0), rest(2)],
            &[fixed(1, -5), rest(2)],
            &[fixed(1, MAX_LOAN_AMOUNT + 1), rest(2)],
            &[rest(1), share(1, 10)],
        ];
        for list in refused {
            assert!(check(list).is_err(), "{list:?}");
        }
        let nine: Vec<LoanPayer> = (0..9).map(|n| share(n, 1)).collect();
        assert!(check(&nine).is_err());
        let mut eight: Vec<LoanPayer> = (0..7).map(|n| share(n, 1)).collect();
        eight.push(rest(7));
        assert!(check(&eight).is_ok());
    }
}
