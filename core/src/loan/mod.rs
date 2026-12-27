//! Loans and mortgages: a debt repaid by a French amortization (a constant
//! installment, the monthly rate being the yearly TAN over twelve, interest
//! rounded to the cent on each installment, the last installment paying what
//! is left). A loan never touches a wallet: its installments are expenses the
//! ledger records like any other, usually through the recurring template the
//! loan is linked to. What the loan knows is the debt: how much is left and
//! how each installment splits between capital and interest.
//!
//! The commands carry what the user said, the terms and the events (a rate
//! change, an early repayment); the schedule is worked out again at every
//! read by [`math`], with integer arithmetic only, so editing a term or
//! adding an event dated in the past redraws the whole schedule. Anything
//! that depends on the schedule (an installment that never covers the
//! interest, a final balloon, a repayment larger than the debt) is a
//! [`LoanWarning`], never a refusal: a refusal would depend on the order a
//! rebase gives the events.

pub(crate) mod check;
pub(crate) mod math;
pub(crate) mod payers;

use jiff::civil::Date;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::asset::OwnerShare;

/// The yearly rate in millionths: 3.125% is `31_250`, 100% is `1_000_000`.
pub const FULL_RATE_PPM: u32 = 1_000_000;
/// The highest yearly rate a loan accepts, 50%.
pub const MAX_RATE_PPM: u32 = 500_000;
/// The longest loan, in monthly installments: 50 years.
pub const MAX_MONTHS: u32 = 600;
/// The largest amount a loan's terms or events carry, minor units: its
/// principal, a fee, a penalty, a contract installment or an early
/// repayment (100 million euros). Within it, and the bounds above, the
/// schedule's arithmetic never overflows, so a query never fails on what
/// the commands accepted.
pub const MAX_LOAN_AMOUNT: i64 = 10_000_000_000;
/// The most templates a loan's installments are paid by.
pub const MAX_PAYERS: usize = 8;

/// A payer's part of every installment (payment + fee). Tagged by `type`
/// in the log.
///
/// For one due date the parts are worked out in this order: each `Fixed`
/// part, in the payers' order, takes `min(amount, what is left)`; each
/// `Share` then takes `bp / 10_000` of what the fixed parts left, rounded
/// down; the `Rest` takes what is left after all of them. Without a `Rest`
/// (shares only) the cents the rounding leaves go one each to the largest
/// remainders, ties to the earlier payer. The parts are never negative and
/// always sum to the installment. A fixed part larger than what is left is
/// cut to it (the payers after it, and the rest, get 0): a
/// [`LoanWarning::FixedPartsAboveInstallment`], never a refusal.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum PayerPart {
    /// Basis points of what the fixed parts leave, `1..=10_000`.
    Share { bp: u32 },
    /// Minor units, `0 < amount <= MAX_LOAN_AMOUNT`.
    Fixed { amount: i64 },
    /// Whatever the others leave.
    Rest,
}

/// One template paying a loan's installments, with its part.
///
/// A list of payers (`SetLoanPayers`) is valid when it has at most
/// [`MAX_PAYERS`] entries, names each template once, each an active expense
/// template of the vault paying no other loan (archived loans included),
/// and its parts are either
/// - with one `Rest`: any `Fixed` and `Share` parts, the shares summing to
///   less than 10.000;
/// - without a `Rest`: `Share` parts only, summing to exactly 10.000.
///
/// An empty list leaves the loan without payers. The old link
/// (`CreateLoan.recurring_id`, `SetLoanRecurring`) is one payer `Rest`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct LoanPayer {
    pub recurring_id: Uuid,
    pub part: PayerPart,
}

/// How the installment is set, for the loan or for the stretch after a rate
/// change. Stored as data inside the loan's JSON, tagged by `installment`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "installment", rename_all = "snake_case")]
pub enum LoanInstallment {
    /// Worked out by the amortization formula on the residual debt.
    Computed,
    /// The amount the contract or the bank's letter states, minor units,
    /// `> 0`. Above the formula the loan ends early with a smaller last
    /// installment; below it a balloon is left at the end (a warning).
    Contract { amount: i64 },
}

/// What an early repayment keeps.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum PrepaymentMode {
    /// Keeps the installment: the loan ends earlier.
    Shorten,
    /// Keeps the end: the installment is worked out again on the residual.
    Lower,
}

/// Something that changes a loan's schedule from a date on. Tagged by
/// `event` in the log.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum LoanEvent {
    /// A new yearly rate for the installments due after `date` (the one due
    /// on `date` accrued at the old rate), the remaining number of
    /// installments unchanged.
    RateChange {
        #[serde(with = "crate::when::serde_date")]
        date: Date,
        annual_rate_ppm: u32,
        installment: LoanInstallment,
    },
    /// An early repayment of `amount` minor units on `date`, applied after
    /// the last installment due on or before it (to the principal when it
    /// comes before the first one), clipped to the residual: as much as the
    /// residual pays the loan off. `fee` is the penalty, a cost only.
    Prepayment {
        #[serde(with = "crate::when::serde_date")]
        date: Date,
        amount: i64,
        mode: PrepaymentMode,
        fee: i64,
    },
}

impl LoanEvent {
    /// The day the event takes effect.
    #[must_use]
    pub const fn date(&self) -> Date {
        match self {
            Self::RateChange { date, .. } | Self::Prepayment { date, .. } => *date,
        }
    }
}

/// What a loan was agreed on.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct LoanTerms {
    /// The amount borrowed, minor units, `> 0`.
    pub principal: i64,
    /// The TAN, yearly, in millionths: `0..=MAX_RATE_PPM`.
    pub annual_rate_ppm: u32,
    /// Monthly installments: `1..=MAX_MONTHS`.
    pub months: u32,
    /// The first installment's due date; the next ones fall on the same day
    /// of each following month, the month's last day when it is shorter.
    #[serde(with = "crate::when::serde_date")]
    pub first_due: Date,
    pub installment: LoanInstallment,
    /// Paid once when the loan is signed (application, survey, substitute
    /// tax…), minor units, `>= 0`: they count in the TAEG and in the cost.
    #[serde(default)]
    #[uniffi(default = 0)]
    pub upfront_fees: i64,
    /// Paid with every installment (collection fee), minor units, `>= 0`.
    #[serde(default)]
    #[uniffi(default = 0)]
    pub installment_fee: i64,
}

/// The fields `UpdateLoan` can change. `None` leaves the field as it is; a
/// blank `name` is refused, a blank `note` clears it.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct LoanPatch {
    #[uniffi(default = None)]
    pub name: Option<String>,
    #[uniffi(default = None)]
    pub note: Option<String>,
    #[uniffi(default = None)]
    pub principal: Option<i64>,
    #[uniffi(default = None)]
    pub annual_rate_ppm: Option<u32>,
    #[uniffi(default = None)]
    pub months: Option<u32>,
    #[uniffi(default = None)]
    #[serde(default, with = "crate::when::serde_date::option")]
    pub first_due: Option<Date>,
    #[uniffi(default = None)]
    pub installment: Option<LoanInstallment>,
    #[uniffi(default = None)]
    pub upfront_fees: Option<i64>,
    #[uniffi(default = None)]
    pub installment_fee: Option<i64>,
}

impl LoanPatch {
    /// A patch that carries no field at all changes nothing.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.name.is_none()
            && self.note.is_none()
            && self.principal.is_none()
            && self.annual_rate_ppm.is_none()
            && self.months.is_none()
            && self.first_due.is_none()
            && self.installment.is_none()
            && self.upfront_fees.is_none()
            && self.installment_fee.is_none()
    }
}

/// One event of a loan with its id, the id of the `AddLoanEvent` that made
/// it: a v7 id, so ids order events made on the same day.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct LoanEventView {
    pub id: Uuid,
    pub event: LoanEvent,
}

/// A loan as the UI sees it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LoanView {
    pub id: Uuid,
    pub name: String,
    pub note: Option<String>,
    pub terms: LoanTerms,
    /// By date, then by id.
    pub events: Vec<LoanEventView>,
    /// The templates that record the installments, in their order; empty
    /// when nobody is linked.
    pub payers: Vec<LoanPayer>,
    pub archived: bool,
    pub created_by: String,
    /// The home the loan is on, if any.
    #[uniffi(default = None)]
    pub asset_id: Option<Uuid>,
    /// The effective owners: the home's while linked to an active one, else
    /// the loan's own, else its author at 100%.
    #[uniffi(default = [])]
    pub owners: Vec<OwnerShare>,
    /// `false` when `owners` is the author by default («da confermare»).
    #[uniffi(default = false)]
    pub owners_set: bool,
}

/// One installment of a schedule.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LoanScheduleRow {
    /// From 1.
    pub number: u32,
    pub due_date: Date,
    /// Interest + capital, minor units, the fee excluded.
    pub payment: i64,
    pub interest: i64,
    pub capital: i64,
    /// The installment fee paid with it.
    pub fee: i64,
    /// The debt left once this installment and the events after it are
    /// applied.
    pub residual: i64,
    /// The yearly rate this installment's interest was worked out at.
    pub annual_rate_ppm: u32,
    /// The events applied right after this installment, in order.
    pub event_ids: Vec<Uuid>,
}

/// Something in a schedule that is likely a typing mistake or worth a look.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LoanWarning {
    /// From installment `number` on, the installment does not cover the
    /// interest: the debt would never go down.
    InstallmentBelowInterest { number: u32 },
    /// A contract installment below the formula leaves `amount` to pay with
    /// the last installment.
    Balloon { amount: i64 },
    /// An early repayment larger than the residual was cut to it.
    PrepaymentClipped { event_id: Uuid },
    /// An event dated after the loan's end (a shortened one, often).
    EventAfterEnd { event_id: Uuid },
    /// From installment `number` on, the payers' fixed parts add up to more
    /// than the installment: they are cut to it and the rest gets 0.
    FixedPartsAboveInstallment { number: u32 },
}

/// A loan's whole schedule, its events applied.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LoanSchedule {
    pub rows: Vec<LoanScheduleRow>,
    /// Early repayments applied before the first installment.
    pub event_ids_before_first: Vec<Uuid>,
    pub total_interest: i64,
    /// Every installment fee.
    pub total_fees: i64,
    /// Early repayments, as applied (clipped).
    pub total_prepaid: i64,
    /// Early repayment penalties.
    pub total_penalties: i64,
    /// Installments + upfront fees + installment fees + repayments +
    /// penalties − principal: what the loan costs on top of what was
    /// borrowed, events included.
    pub total_cost: i64,
    /// The TAEG of the terms alone (EU Directive 2008/48: a standard year of
    /// twelve equal months, the rate held for the whole loan), in millionths;
    /// `None` when it cannot be worked out (a schedule that never ends).
    pub taeg_ppm: Option<u32>,
    pub warnings: Vec<LoanWarning>,
}

/// A loan on a given day: what the Patrimonio tab lists.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LoanOverview {
    pub loan_id: Uuid,
    /// The debt after every installment due on or before the day and every
    /// early repayment dated on or before it.
    pub residual: i64,
    /// Installments due on or before the day.
    pub paid_count: u32,
    /// Installments of the schedule.
    pub total_count: u32,
    /// The next installment after the day, with its fee.
    pub next_due: Option<Date>,
    pub next_payment: Option<i64>,
    /// The principal less `residual`: the installments' capital and the
    /// early repayments.
    pub capital_repaid: i64,
    /// The interest of the installments due on or before the day.
    pub interest_paid: i64,
    /// The interest of the installments due after it.
    pub interest_left: i64,
    /// The last installment's due date.
    pub end_date: Option<Date>,
    pub taeg_ppm: Option<u32>,
    pub total_cost: i64,
    /// What each payer recorded, in the payers' order.
    pub payers: Vec<PayerOverview>,
    /// The schedule's months up to the day in which every payer recorded
    /// its period; `None` without payers.
    pub registered_months: Option<u32>,
    /// What the payers recorded in the months of the installments due on
    /// or before the day, the months `due_amount` covers: a run made before
    /// its month's due date, or after the loan's end, is in a payer's
    /// `registered_amount` but not here.
    pub registered_amount: i64,
    /// Payment + fee of the installments due on or before the day.
    pub due_amount: i64,
    pub warnings: Vec<LoanWarning>,
}

/// What one payer template recorded of a loan up to a day. Informative: an
/// edited row, a skipped month or history older than the vault all make it
/// differ from the schedule, and none of them is an error.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PayerOverview {
    pub recurring_id: Uuid,
    /// Executed periods, their transaction still live, from the month of
    /// `first_due` to the day's.
    pub registered_count: u32,
    /// The sum of those transactions' own amounts, not the template's.
    pub registered_amount: i64,
}

/// What one payer template should record for one due date: its part of the
/// schedule's payment plus the installment fee.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LinkedInstallment {
    pub recurring_id: Uuid,
    pub due_date: Date,
    pub amount: i64,
}
