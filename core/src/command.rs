//! Commands: the only way to change a vault.

use crate::when::OffsetDateTime;
use jiff::civil::Date;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    Currency, FlowMode,
    allocation::{AllocationLine, AllocationMove, AllocationPlanPatch},
    asset::{AssetKind, AssetPatch, OwnerShare},
    holding::{HoldingDetails, HoldingOperation, HoldingPatch, HoldingPlan, HoldingPrice},
    loan::{LoanEvent, LoanPatch, LoanPayer, LoanTerms},
    recurring::Schedule,
    store::str_enum,
};

/// Kind of a transaction.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TransactionKind {
    Income,
    Expense,
    Refund,
    TransferWallet,
    TransferFlow,
}

// `transactions.kind` and `recurring_templates.kind`.
str_enum!(TransactionKind {
    Income => "income",
    Expense => "expense",
    Refund => "refund",
    TransferWallet => "transfer_wallet",
    TransferFlow => "transfer_flow",
});

impl TransactionKind {
    /// Transfers never count in statistics.
    #[must_use]
    pub const fn is_transfer(self) -> bool {
        matches!(self, Self::TransferWallet | Self::TransferFlow)
    }
}

/// Payload shared by income, expense and refund.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Entry {
    /// Absolute amount in minor units, `> 0`.
    pub amount: i64,
    /// `None` = the only active wallet of the vault.
    pub wallet_id: Option<Uuid>,
    /// `None` = the vault's Unallocated flow.
    pub flow_id: Option<Uuid>,
    /// Free text resolved by key, then alias; blank = Uncategorized.
    pub category: Option<String>,
    pub note: Option<String>,
    pub occurred_at: OffsetDateTime,
    /// Who the row is for, when that is not the author: a member of the vault
    /// recording on someone else's behalf. `None` or blank = the author.
    ///
    /// Resolved when the command is applied, never stored as the author's
    /// name, and left out of the JSON when `None`: a log written before the
    /// field existed replays exactly as it did, every row on its author.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub person: Option<String>,
}

/// One unit of change. Serialized as JSON in the log with a `kind` tag.
///
/// Conventions shared by every `Update*` command: an `Option` field left as
/// `None` is untouched; a text field set to a blank string clears it (note)
/// or falls back to the system default (category = Uncategorized).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Command {
    /// The vault id is the command id.
    CreateVault {
        name: String,
        currency: Currency,
    },
    /// The name is a label: any non-blank name, even one another vault of the
    /// same owner already has. The currency never changes: every amount in the
    /// log is in it.
    RenameVault {
        name: String,
    },
    /// Drops the vault with everything in it: wallets, flows, categories,
    /// transactions, recurring templates. The log stays, so the deletion
    /// replicates like any other command and a member's pull applies it.
    /// Only the owner (the author of `CreateVault`) may send it; every later
    /// command on the vault is refused with `not_found`.
    DeleteVault,

    /// Non-zero `opening_balance` creates an opening transaction on
    /// Unallocated with the system category `opening`.
    CreateWallet {
        name: String,
        opening_balance: i64,
        occurred_at: OffsetDateTime,
    },
    RenameWallet {
        wallet_id: Uuid,
        name: String,
    },
    /// Requires a zero balance. Archived wallets refuse new legs.
    ArchiveWallet {
        wallet_id: Uuid,
    },
    RestoreWallet {
        wallet_id: Uuid,
    },

    /// Positive `opening_allocation` moves money from Unallocated into the new
    /// flow, subject to its cap.
    CreateFlow {
        name: String,
        mode: FlowMode,
        allow_negative: bool,
        opening_allocation: i64,
        occurred_at: OffsetDateTime,
    },
    /// Only the given fields change. A new cap must already hold for the
    /// current balance (net) or the cumulative income (income-capped);
    /// `allow_negative = false` requires a non-negative balance. Unallocated
    /// cannot be updated.
    UpdateFlow {
        flow_id: Uuid,
        name: Option<String>,
        mode: Option<FlowMode>,
        allow_negative: Option<bool>,
    },
    /// Requires a zero balance. Archived flows refuse new legs.
    ArchiveFlow {
        flow_id: Uuid,
    },
    RestoreFlow {
        flow_id: Uuid,
    },

    CreateCategory {
        name: String,
    },
    /// System categories cannot be renamed. Transactions follow the category
    /// by id, so nothing else changes.
    RenameCategory {
        category_id: Uuid,
        name: String,
    },
    /// Archived categories are refused on new and updated transactions;
    /// existing ones keep pointing at them. System categories cannot be
    /// archived.
    ArchiveCategory {
        category_id: Uuid,
    },
    RestoreCategory {
        category_id: Uuid,
    },
    /// `alias` is normalized like a category name and must be unique across
    /// category keys and aliases of the vault. Not allowed on system
    /// categories.
    AddAlias {
        category_id: Uuid,
        alias: String,
    },
    /// Matched by normalized key.
    RemoveAlias {
        category_id: Uuid,
        alias: String,
    },
    /// Repoints every transaction of `source` to `target`, moves the aliases,
    /// adds the source name as an alias of the target (unless the target is
    /// a system category) and deletes the source, so its key is free for the
    /// alias. Refused when `Core::preview_merge` reports conflicts.
    MergeCategory {
        source_id: Uuid,
        target_id: Uuid,
    },

    Income(Entry),
    Expense(Entry),
    Refund(Entry),
    TransferWallet {
        amount: i64,
        from_wallet_id: Uuid,
        to_wallet_id: Uuid,
        note: Option<String>,
        occurred_at: OffsetDateTime,
    },
    TransferFlow {
        amount: i64,
        from_flow_id: Uuid,
        to_flow_id: Uuid,
        note: Option<String>,
        occurred_at: OffsetDateTime,
    },
    /// Partial update; the patch must carry at least one field. The kind
    /// never changes (void and recreate instead). Caps and non-negativity are
    /// re-checked on the resulting legs; nothing changes on failure.
    UpdateTransaction {
        transaction_id: Uuid,
        patch: TransactionPatch,
    },
    /// Soft delete. Never blocked by caps or non-negativity.
    VoidTransaction {
        transaction_id: Uuid,
    },
    /// Takes a void back: the same row, id and links, is live again. Refused
    /// when it would break a cap, overdraw a flow that may not go negative or
    /// leave money in an archived wallet or flow, and for a transfer of an
    /// allocation period that was reopened.
    RestoreTransaction {
        transaction_id: Uuid,
    },

    /// A template that the user materializes period by period: `Income`,
    /// `Expense`, `Refund` or `TransferWallet` (never `TransferFlow`). The
    /// template id is the command id. A transfer moves from `wallet_id` to
    /// `to_wallet_id`, both required and different, and has no flow,
    /// category or owner; an entry has no `to_wallet_id`.
    CreateRecurring {
        transaction_kind: TransactionKind,
        /// Absolute, `> 0`.
        amount: i64,
        /// `None` = the only active wallet at execution time.
        wallet_id: Option<Uuid>,
        /// `None` = Unallocated.
        flow_id: Option<Uuid>,
        /// Free text, resolved at execution time; blank = Uncategorized.
        category: Option<String>,
        note: Option<String>,
        schedule: Schedule,
        /// Whose template it is, the person an execution is meant for; `None`
        /// or blank = the author. Left out of the JSON when `None`, like
        /// [`Entry::person`].
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        owner: Option<String>,
        /// A transfer's destination wallet; `None` for an entry. Left out of
        /// the JSON when `None`, so an entry template serializes as it
        /// always did.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        to_wallet_id: Option<Uuid>,
    },
    /// Partial update; the patch must carry at least one field. Past runs are
    /// not touched.
    UpdateRecurring {
        recurring_id: Uuid,
        patch: RecurringPatch,
    },
    ArchiveRecurring {
        recurring_id: Uuid,
    },
    RestoreRecurring {
        recurring_id: Uuid,
    },
    /// Materializes the period `period_date` of a template as a transaction
    /// whose id is the command id. `period_date` must be a due date of the
    /// schedule that has not been executed or skipped yet.
    ExecuteRecurring {
        recurring_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        period_date: Date,
        occurred_at: OffsetDateTime,
        /// The person of the transaction; the app sends the template's owner.
        /// `None` or blank = the author, whoever owns the template: reading
        /// the owner when the command is applied would let a later change of
        /// owner rewrite past executions on replay.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        person: Option<String>,
        /// The amount of this period, minor units, `> 0`: a linked loan's
        /// installment for that due date, which the app reads from the
        /// schedule so a rate change reaches the ledger. `None` = the
        /// template's amount. Carried, never looked up when the command is
        /// applied, so a later change to the loan never rewrites a recorded
        /// installment on replay. Left out of the JSON when `None`.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        amount: Option<i64>,
    },
    /// Marks a due period as handled without a transaction.
    SkipRecurring {
        recurring_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        period_date: Date,
    },

    /// The vault's allocation plan: `lines`, in priority order, shared out of
    /// Unallocated once per period of `schedule`. A vault holds at most one
    /// plan; its id is the command id. `lines` is not empty, names each
    /// envelope once and never Unallocated.
    CreateAllocationPlan {
        schedule: Schedule,
        lines: Vec<AllocationLine>,
    },
    /// Partial update; the patch must carry at least one field. `lines`
    /// replaces the whole list. Past runs are not touched.
    UpdateAllocationPlan {
        plan_id: Uuid,
        patch: AllocationPlanPatch,
    },
    /// Shares out one due period: a `transfer_flow` transaction from
    /// Unallocated per move, with ids derived from the command id. The
    /// amounts are worked out by the app (`Core::preview_allocation`) and
    /// only checked here, so a later change to the plan never rewrites
    /// history. `period_date` must be due, undecided and later than every
    /// decided period; deciding it closes the older ones still due.
    ExecuteAllocation {
        plan_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        period_date: Date,
        occurred_at: OffsetDateTime,
        /// The total the moves were worked out on; the moves add up to no
        /// more than it.
        total: i64,
        /// Not empty, one per envelope, never Unallocated, each `> 0`.
        moves: Vec<AllocationMove>,
        /// The note of every transfer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        note: Option<String>,
    },
    /// Marks a due period as decided without moving anything. The incomes it
    /// saw stay in Unallocated: the next period counts from here.
    SkipAllocation {
        plan_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        period_date: Date,
    },
    /// Undoes the decision on the plan's latest decided period: voids the
    /// transfers it made that are still live and makes the period due again.
    ReopenAllocation {
        plan_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        period_date: Date,
    },

    /// A loan or a mortgage; its id is the command id. `recurring_id` makes
    /// that template the loan's only payer, taking every installment whole
    /// (one [`crate::loan::PayerPart::Rest`]): an active expense template of
    /// the vault that pays no other loan. Kept for the logs that have it;
    /// the app sends `None` and then `SetLoanPayers`.
    CreateLoan {
        name: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        note: Option<String>,
        terms: LoanTerms,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        recurring_id: Option<Uuid>,
    },
    /// Partial update; the patch must carry at least one field. The
    /// schedule is worked out again from the new terms.
    UpdateLoan {
        loan_id: Uuid,
        patch: LoanPatch,
    },
    /// Makes the template the loan's only payer, taking every installment
    /// whole, or leaves the loan without payers with `None`: the same as
    /// `SetLoanPayers` with one `Rest` payer or none. Kept for the logs that
    /// have it; the app sends `SetLoanPayers`.
    SetLoanRecurring {
        loan_id: Uuid,
        recurring_id: Option<Uuid>,
    },
    ArchiveLoan {
        loan_id: Uuid,
    },
    RestoreLoan {
        loan_id: Uuid,
    },
    /// A rate change or an early repayment; its id is the command id.
    AddLoanEvent {
        loan_id: Uuid,
        event: LoanEvent,
    },
    /// Takes back a `CreateLoan`: drops the loan's own row, with its owners
    /// and its place on a home. Refused while the loan is archived, has
    /// payers or has events: those are taken off first, each by its command,
    /// so nothing another member added goes with it unseen.
    DeleteLoan {
        loan_id: Uuid,
    },
    RemoveLoanEvent {
        loan_id: Uuid,
        event_id: Uuid,
    },
    /// The templates that record the loan's installments, each with its
    /// part, replacing the whole list; empty = nobody. See
    /// [`crate::loan::LoanPayer`] for what a valid list is. The loan must be
    /// active.
    SetLoanPayers {
        loan_id: Uuid,
        payers: Vec<LoanPayer>,
    },
    /// Who the loan's debt belongs to, for a loan on no home; see
    /// [`crate::asset::OwnerShare`] for a valid list. Accepted while the
    /// loan is on a home too: stored, and ignored until it leaves it.
    SetLoanOwners {
        loan_id: Uuid,
        owners: Vec<OwnerShare>,
    },
    /// Takes back the first `SetLoanOwners`: the loan is its author's at 100%
    /// again, as one never given owners. A loan with none is left as it is.
    ClearLoanOwners {
        loan_id: Uuid,
    },
    /// Puts the active loan on an active home of the vault, or takes it off
    /// with `None`. Many loans may be on one home.
    SetLoanAsset {
        loan_id: Uuid,
        asset_id: Option<Uuid>,
    },

    /// A home the vault's people own; its id is the command id. `value` is
    /// the deed price, `0 < value <= MAX_LOAN_AMOUNT`; it counts from
    /// `acquired_on` on.
    CreateAsset {
        asset_kind: AssetKind,
        name: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[uniffi(default = None)]
        note: Option<String>,
        value: i64,
        #[serde(with = "crate::when::serde_date")]
        acquired_on: Date,
        owners: Vec<OwnerShare>,
    },
    /// Partial update of an active asset; the patch must carry at least one
    /// field.
    UpdateAsset {
        asset_id: Uuid,
        patch: AssetPatch,
    },
    /// An archived asset counts nothing; its loans stay linked.
    /// Takes back a `CreateAsset`: drops the asset's row. Refused while it is
    /// archived or any loan, archived ones included, is on it.
    DeleteAsset {
        asset_id: Uuid,
    },
    ArchiveAsset {
        asset_id: Uuid,
    },
    RestoreAsset {
        asset_id: Uuid,
    },

    /// An ETF, a crypto or another security the vault's people hold; its id
    /// is the command id. No movement: the ledger does not know it.
    CreateHolding {
        details: HoldingDetails,
        owners: Vec<OwnerShare>,
    },
    /// Partial update of an active holding; the patch must carry at least one
    /// field.
    UpdateHolding {
        holding_id: Uuid,
        patch: HoldingPatch,
    },
    /// An archived holding counts nothing.
    ArchiveHolding {
        holding_id: Uuid,
    },
    /// Brings back a deleted holding as it was, or else an archived one.
    RestoreHolding {
        holding_id: Uuid,
    },
    /// Out of every list, with its prices, until `RestoreHolding`.
    DeleteHolding {
        holding_id: Uuid,
    },
    /// The price of one unit on a day, in place of that day's if any.
    SetHoldingPrice {
        holding_id: Uuid,
        price: HoldingPrice,
    },
    /// Forgets the price of a day; the latest one left counts again.
    RemoveHoldingPrice {
        holding_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        date: Date,
    },
    /// A purchase or a sale of an active holding; its id is the command id.
    /// `plan_date` is the due date of the savings plan's installment it is, a
    /// purchase of a month not recorded or skipped yet; the plan itself is not
    /// asked, since another member may have just changed it.
    AddHoldingOperation {
        holding_id: Uuid,
        operation: HoldingOperation,
        #[serde(
            default,
            with = "crate::when::serde_date::option",
            skip_serializing_if = "Option::is_none"
        )]
        #[uniffi(default = None)]
        plan_date: Option<Date>,
    },
    /// Replaces the whole operation; the installment it is stays.
    UpdateHoldingOperation {
        holding_id: Uuid,
        operation_id: Uuid,
        operation: HoldingOperation,
    },
    /// Refused when a sale would be left with nothing to sell. Its
    /// installment is due again.
    RemoveHoldingOperation {
        holding_id: Uuid,
        operation_id: Uuid,
    },
    /// Brings back a removed operation as it was.
    RestoreHoldingOperation {
        holding_id: Uuid,
        operation_id: Uuid,
    },
    /// The savings plan of an active holding, in place of the one it has;
    /// `None` takes it away. What was recorded or skipped stays.
    SetHoldingPlan {
        holding_id: Uuid,
        plan: Option<HoldingPlan>,
    },
    /// The broker bought nothing for the installment due on `date`.
    SkipHoldingInstallment {
        holding_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        date: Date,
    },
    /// Takes a skip back: the installment is due again.
    ReopenHoldingInstallment {
        holding_id: Uuid,
        #[serde(with = "crate::when::serde_date")]
        date: Date,
    },
}

/// The fields [`Command::UpdateTransaction`] can change.
///
/// Every field is optional and `None` means "leave as is"; a blank string
/// clears the note, puts the category back to Uncategorized or gives the row
/// back to whoever recorded it. Which fields apply depends on the kind of the
/// transaction being patched: `wallet_id`, `flow_id`, `category` and `person`
/// belong to entries, `from_id` and `to_id` to transfers, and mixing the two
/// is refused.
///
/// Reserved: under a UUID v5 id, a patch of `wallet_id`, `from_id` or
/// `to_id` alone is a statement import's claim or move ([`crate::statement`]).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct TransactionPatch {
    /// Absolute, `> 0`.
    #[uniffi(default = None)]
    pub amount: Option<i64>,
    #[uniffi(default = None)]
    pub occurred_at: Option<OffsetDateTime>,
    /// Entries only; blank = Uncategorized.
    #[uniffi(default = None)]
    pub category: Option<String>,
    /// Blank = clear.
    #[uniffi(default = None)]
    pub note: Option<String>,
    /// Entries only.
    #[uniffi(default = None)]
    pub wallet_id: Option<Uuid>,
    /// Entries only.
    #[uniffi(default = None)]
    pub flow_id: Option<Uuid>,
    /// Transfers only; a wallet id or a flow id matching the kind.
    #[uniffi(default = None)]
    pub from_id: Option<Uuid>,
    /// Transfers only.
    #[uniffi(default = None)]
    pub to_id: Option<Uuid>,
    /// Entries only; blank = the author of the transaction (`created_by`).
    /// Left out of the JSON when `None`, so a patch without it serializes as
    /// it always did.
    #[serde(skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub person: Option<String>,
}

impl TransactionPatch {
    /// A patch that carries no field at all changes nothing.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.amount.is_none()
            && self.occurred_at.is_none()
            && self.category.is_none()
            && self.note.is_none()
            && self.wallet_id.is_none()
            && self.flow_id.is_none()
            && self.from_id.is_none()
            && self.to_id.is_none()
            && self.person.is_none()
    }
}

/// The fields [`Command::UpdateRecurring`] can change. `None` leaves the
/// field as it is.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct RecurringPatch {
    /// Absolute, `> 0`.
    #[uniffi(default = None)]
    pub amount: Option<i64>,
    #[uniffi(default = None)]
    pub wallet_id: Option<Uuid>,
    #[uniffi(default = None)]
    pub flow_id: Option<Uuid>,
    /// Blank = Uncategorized.
    #[uniffi(default = None)]
    pub category: Option<String>,
    /// Blank = clear.
    #[uniffi(default = None)]
    pub note: Option<String>,
    #[uniffi(default = None)]
    pub schedule: Option<Schedule>,
    /// Disabled templates are never pending.
    #[uniffi(default = None)]
    pub enabled: Option<bool>,
    /// Blank = the author of the template. Left out of the JSON when `None`.
    #[serde(skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub owner: Option<String>,
    /// Transfer templates only: the destination wallet. Left out of the JSON
    /// when `None`.
    #[serde(skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub to_wallet_id: Option<Uuid>,
}

impl RecurringPatch {
    /// A patch that carries no field at all changes nothing.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.amount.is_none()
            && self.wallet_id.is_none()
            && self.flow_id.is_none()
            && self.category.is_none()
            && self.note.is_none()
            && self.schedule.is_none()
            && self.enabled.is_none()
            && self.owner.is_none()
            && self.to_wallet_id.is_none()
    }
}

/// Where a command names somebody, read from [`person_slot`].
enum PersonSlot<P, O> {
    /// One person or owner, `None` or blank for the default.
    One(P),
    /// A list of owners.
    Owners(O),
    Nobody,
}

/// The [`PersonSlot`] of a command. A macro rather than a method so that one
/// list of variants serves both `&Command` and `&mut Command`: the fields are
/// borrowed as the command is.
macro_rules! person_slot {
    ($command:expr) => {
        match $command {
            Self::Income(Entry { person, .. })
            | Self::Expense(Entry { person, .. })
            | Self::Refund(Entry { person, .. })
            | Self::CreateRecurring { owner: person, .. }
            | Self::ExecuteRecurring { person, .. }
            | Self::UpdateTransaction {
                patch: TransactionPatch { person, .. },
                ..
            }
            | Self::UpdateRecurring {
                patch: RecurringPatch { owner: person, .. },
                ..
            } => PersonSlot::One(person),
            Self::CreateAsset { owners, .. }
            | Self::CreateHolding { owners, .. }
            | Self::UpdateHolding {
                patch:
                    HoldingPatch {
                        owners: Some(owners),
                        ..
                    },
                ..
            }
            | Self::SetLoanOwners { owners, .. }
            | Self::UpdateAsset {
                patch:
                    AssetPatch {
                        owners: Some(owners),
                        ..
                    },
                ..
            } => PersonSlot::Owners(owners),
            Self::UpdateAsset {
                patch: AssetPatch { owners: None, .. },
                ..
            }
            | Self::CreateVault { .. }
            | Self::RenameVault { .. }
            | Self::DeleteVault
            | Self::CreateWallet { .. }
            | Self::RenameWallet { .. }
            | Self::ArchiveWallet { .. }
            | Self::RestoreWallet { .. }
            | Self::CreateFlow { .. }
            | Self::UpdateFlow { .. }
            | Self::ArchiveFlow { .. }
            | Self::RestoreFlow { .. }
            | Self::CreateCategory { .. }
            | Self::RenameCategory { .. }
            | Self::ArchiveCategory { .. }
            | Self::RestoreCategory { .. }
            | Self::AddAlias { .. }
            | Self::RemoveAlias { .. }
            | Self::MergeCategory { .. }
            | Self::TransferWallet { .. }
            | Self::TransferFlow { .. }
            | Self::VoidTransaction { .. }
            | Self::RestoreTransaction { .. }
            | Self::ArchiveRecurring { .. }
            | Self::RestoreRecurring { .. }
            | Self::SkipRecurring { .. }
            | Self::CreateAllocationPlan { .. }
            | Self::UpdateAllocationPlan { .. }
            | Self::ExecuteAllocation { .. }
            | Self::SkipAllocation { .. }
            | Self::ReopenAllocation { .. }
            | Self::CreateLoan { .. }
            | Self::UpdateLoan { .. }
            | Self::SetLoanRecurring { .. }
            | Self::ArchiveLoan { .. }
            | Self::RestoreLoan { .. }
            | Self::AddLoanEvent { .. }
            | Self::RemoveLoanEvent { .. }
            | Self::DeleteLoan { .. }
            | Self::ClearLoanOwners { .. }
            | Self::DeleteAsset { .. }
            | Self::SetLoanPayers { .. }
            | Self::SetLoanAsset { .. }
            | Self::ArchiveAsset { .. }
            | Self::RestoreAsset { .. }
            | Self::UpdateHolding {
                patch: HoldingPatch { owners: None, .. },
                ..
            }
            | Self::ArchiveHolding { .. }
            | Self::RestoreHolding { .. }
            | Self::DeleteHolding { .. }
            | Self::SetHoldingPrice { .. }
            | Self::RemoveHoldingPrice { .. }
            | Self::AddHoldingOperation { .. }
            | Self::UpdateHoldingOperation { .. }
            | Self::RemoveHoldingOperation { .. }
            | Self::RestoreHoldingOperation { .. }
            | Self::SetHoldingPlan { .. }
            | Self::SkipHoldingInstallment { .. }
            | Self::ReopenHoldingInstallment { .. } => PersonSlot::Nobody,
        }
    };
}

impl Command {
    /// Tag stored in `commands.kind`: the serde tag of the variant, as
    /// `every_kind_name_is_the_serde_tag` checks in `tests/date_golden.rs`.
    #[must_use]
    pub const fn kind_name(&self) -> &'static str {
        match self {
            Self::CreateVault { .. } => "create_vault",
            Self::RenameVault { .. } => "rename_vault",
            Self::DeleteVault => "delete_vault",
            Self::CreateWallet { .. } => "create_wallet",
            Self::RenameWallet { .. } => "rename_wallet",
            Self::ArchiveWallet { .. } => "archive_wallet",
            Self::RestoreWallet { .. } => "restore_wallet",
            Self::CreateFlow { .. } => "create_flow",
            Self::UpdateFlow { .. } => "update_flow",
            Self::ArchiveFlow { .. } => "archive_flow",
            Self::RestoreFlow { .. } => "restore_flow",
            Self::CreateCategory { .. } => "create_category",
            Self::RenameCategory { .. } => "rename_category",
            Self::ArchiveCategory { .. } => "archive_category",
            Self::RestoreCategory { .. } => "restore_category",
            Self::AddAlias { .. } => "add_alias",
            Self::RemoveAlias { .. } => "remove_alias",
            Self::MergeCategory { .. } => "merge_category",
            Self::Income(_) => "income",
            Self::Expense(_) => "expense",
            Self::Refund(_) => "refund",
            Self::TransferWallet { .. } => "transfer_wallet",
            Self::TransferFlow { .. } => "transfer_flow",
            Self::UpdateTransaction { .. } => "update_transaction",
            Self::VoidTransaction { .. } => "void_transaction",
            Self::RestoreTransaction { .. } => "restore_transaction",
            Self::CreateRecurring { .. } => "create_recurring",
            Self::UpdateRecurring { .. } => "update_recurring",
            Self::ArchiveRecurring { .. } => "archive_recurring",
            Self::RestoreRecurring { .. } => "restore_recurring",
            Self::ExecuteRecurring { .. } => "execute_recurring",
            Self::SkipRecurring { .. } => "skip_recurring",
            Self::CreateAllocationPlan { .. } => "create_allocation_plan",
            Self::UpdateAllocationPlan { .. } => "update_allocation_plan",
            Self::ExecuteAllocation { .. } => "execute_allocation",
            Self::SkipAllocation { .. } => "skip_allocation",
            Self::ReopenAllocation { .. } => "reopen_allocation",
            Self::CreateLoan { .. } => "create_loan",
            Self::UpdateLoan { .. } => "update_loan",
            Self::SetLoanRecurring { .. } => "set_loan_recurring",
            Self::ArchiveLoan { .. } => "archive_loan",
            Self::RestoreLoan { .. } => "restore_loan",
            Self::AddLoanEvent { .. } => "add_loan_event",
            Self::RemoveLoanEvent { .. } => "remove_loan_event",
            Self::DeleteLoan { .. } => "delete_loan",
            Self::ClearLoanOwners { .. } => "clear_loan_owners",
            Self::DeleteAsset { .. } => "delete_asset",
            Self::SetLoanPayers { .. } => "set_loan_payers",
            Self::SetLoanOwners { .. } => "set_loan_owners",
            Self::SetLoanAsset { .. } => "set_loan_asset",
            Self::CreateAsset { .. } => "create_asset",
            Self::UpdateAsset { .. } => "update_asset",
            Self::ArchiveAsset { .. } => "archive_asset",
            Self::RestoreAsset { .. } => "restore_asset",
            Self::CreateHolding { .. } => "create_holding",
            Self::UpdateHolding { .. } => "update_holding",
            Self::ArchiveHolding { .. } => "archive_holding",
            Self::RestoreHolding { .. } => "restore_holding",
            Self::DeleteHolding { .. } => "delete_holding",
            Self::SetHoldingPrice { .. } => "set_holding_price",
            Self::RemoveHoldingPrice { .. } => "remove_holding_price",
            Self::AddHoldingOperation { .. } => "add_holding_operation",
            Self::UpdateHoldingOperation { .. } => "update_holding_operation",
            Self::RemoveHoldingOperation { .. } => "remove_holding_operation",
            Self::RestoreHoldingOperation { .. } => "restore_holding_operation",
            Self::SetHoldingPlan { .. } => "set_holding_plan",
            Self::SkipHoldingInstallment { .. } => "skip_holding_installment",
            Self::ReopenHoldingInstallment { .. } => "reopen_holding_installment",
        }
    }

    /// When the user says it happened, for transaction-like commands.
    #[must_use]
    pub fn occurred_at(&self) -> Option<OffsetDateTime> {
        match self {
            Self::CreateWallet { occurred_at, .. }
            | Self::CreateFlow { occurred_at, .. }
            | Self::TransferWallet { occurred_at, .. }
            | Self::TransferFlow { occurred_at, .. }
            | Self::ExecuteRecurring { occurred_at, .. }
            | Self::ExecuteAllocation { occurred_at, .. } => Some(*occurred_at),
            Self::Income(e) | Self::Expense(e) | Self::Refund(e) => Some(e.occurred_at),
            Self::UpdateTransaction { patch, .. } => patch.occurred_at,
            Self::CreateVault { .. }
            | Self::RenameVault { .. }
            | Self::DeleteVault
            | Self::RenameWallet { .. }
            | Self::ArchiveWallet { .. }
            | Self::RestoreWallet { .. }
            | Self::UpdateFlow { .. }
            | Self::ArchiveFlow { .. }
            | Self::RestoreFlow { .. }
            | Self::CreateCategory { .. }
            | Self::RenameCategory { .. }
            | Self::ArchiveCategory { .. }
            | Self::RestoreCategory { .. }
            | Self::AddAlias { .. }
            | Self::RemoveAlias { .. }
            | Self::MergeCategory { .. }
            | Self::VoidTransaction { .. }
            | Self::RestoreTransaction { .. }
            | Self::CreateRecurring { .. }
            | Self::UpdateRecurring { .. }
            | Self::ArchiveRecurring { .. }
            | Self::RestoreRecurring { .. }
            | Self::SkipRecurring { .. }
            | Self::CreateAllocationPlan { .. }
            | Self::UpdateAllocationPlan { .. }
            | Self::SkipAllocation { .. }
            | Self::ReopenAllocation { .. }
            | Self::CreateLoan { .. }
            | Self::UpdateLoan { .. }
            | Self::SetLoanRecurring { .. }
            | Self::ArchiveLoan { .. }
            | Self::RestoreLoan { .. }
            | Self::AddLoanEvent { .. }
            | Self::RemoveLoanEvent { .. }
            | Self::DeleteLoan { .. }
            | Self::ClearLoanOwners { .. }
            | Self::DeleteAsset { .. }
            | Self::SetLoanPayers { .. }
            | Self::SetLoanOwners { .. }
            | Self::SetLoanAsset { .. }
            | Self::CreateAsset { .. }
            | Self::UpdateAsset { .. }
            | Self::ArchiveAsset { .. }
            | Self::RestoreAsset { .. }
            | Self::CreateHolding { .. }
            | Self::UpdateHolding { .. }
            | Self::ArchiveHolding { .. }
            | Self::RestoreHolding { .. }
            | Self::DeleteHolding { .. }
            | Self::SetHoldingPrice { .. }
            | Self::RemoveHoldingPrice { .. }
            | Self::AddHoldingOperation { .. }
            | Self::UpdateHoldingOperation { .. }
            | Self::RemoveHoldingOperation { .. }
            | Self::RestoreHoldingOperation { .. }
            | Self::SetHoldingPlan { .. }
            | Self::SkipHoldingInstallment { .. }
            | Self::ReopenHoldingInstallment { .. } => None,
        }
    }

    /// Every person or owner the command names, trimmed, in the command's
    /// order: the names a server checks against the members of the vault.
    /// A blank one stands for the author and is left out, so a command that
    /// only relies on the author names nobody.
    #[must_use]
    pub fn named_people(&self) -> Vec<&str> {
        match person_slot!(self) {
            PersonSlot::One(person) => explicit_person(person.as_deref()).into_iter().collect(),
            PersonSlot::Owners(owners) => owner_names(owners),
            PersonSlot::Nobody => Vec::new(),
        }
    }

    /// Renames every person or owner the command names as `from` (compared
    /// trimmed) to `to`, and reports whether it did. A blank one stands for
    /// the author and is left alone: it follows the author by itself. When
    /// the rename makes one person appear twice in a list of owners, the two
    /// entries become one, at the first one's place, with their shares
    /// summed: the list stays valid.
    pub fn rename_person(&mut self, from: &str, to: &str) -> bool {
        match person_slot!(self) {
            PersonSlot::One(person) => {
                if explicit_person(person.as_deref()) != Some(from) {
                    return false;
                }
                *person = Some(to.to_string());
                true
            }
            PersonSlot::Owners(owners) => rename_owner(owners, from, to),
            PersonSlot::Nobody => false,
        }
    }

    /// Capitalizes the note the command writes, when its first word is all
    /// lowercase: `"hotel Roma"` becomes `"Hotel Roma"`, `"iPhone"` stays.
    /// The app calls it before a command enters the log, so the log keeps
    /// the note as the ledger shows it and a replay never rewrites one.
    pub fn capitalize_note(&mut self) {
        let note = match self {
            Self::Income(e) | Self::Expense(e) | Self::Refund(e) => &mut e.note,
            Self::TransferWallet { note, .. }
            | Self::TransferFlow { note, .. }
            | Self::CreateRecurring { note, .. }
            | Self::ExecuteAllocation { note, .. } => note,
            Self::UpdateTransaction { patch, .. } => &mut patch.note,
            Self::UpdateRecurring { patch, .. } => &mut patch.note,
            Self::CreateAsset { note, .. } => note,
            Self::UpdateAsset { patch, .. } => &mut patch.note,
            Self::CreateHolding { details, .. } => &mut details.note,
            Self::UpdateHolding { patch, .. } => &mut patch.note,
            Self::AddHoldingOperation { operation, .. }
            | Self::UpdateHoldingOperation { operation, .. } => &mut operation.note,
            Self::CreateVault { .. }
            | Self::RenameVault { .. }
            | Self::DeleteVault
            | Self::CreateWallet { .. }
            | Self::RenameWallet { .. }
            | Self::ArchiveWallet { .. }
            | Self::RestoreWallet { .. }
            | Self::CreateFlow { .. }
            | Self::UpdateFlow { .. }
            | Self::ArchiveFlow { .. }
            | Self::RestoreFlow { .. }
            | Self::CreateCategory { .. }
            | Self::RenameCategory { .. }
            | Self::ArchiveCategory { .. }
            | Self::RestoreCategory { .. }
            | Self::AddAlias { .. }
            | Self::RemoveAlias { .. }
            | Self::MergeCategory { .. }
            | Self::VoidTransaction { .. }
            | Self::RestoreTransaction { .. }
            | Self::ArchiveRecurring { .. }
            | Self::RestoreRecurring { .. }
            | Self::ExecuteRecurring { .. }
            | Self::SkipRecurring { .. }
            | Self::CreateAllocationPlan { .. }
            | Self::UpdateAllocationPlan { .. }
            | Self::SkipAllocation { .. }
            | Self::ReopenAllocation { .. }
            | Self::CreateLoan { .. }
            | Self::UpdateLoan { .. }
            | Self::SetLoanRecurring { .. }
            | Self::ArchiveLoan { .. }
            | Self::RestoreLoan { .. }
            | Self::AddLoanEvent { .. }
            | Self::RemoveLoanEvent { .. }
            | Self::DeleteLoan { .. }
            | Self::ClearLoanOwners { .. }
            | Self::DeleteAsset { .. }
            | Self::SetLoanPayers { .. }
            | Self::SetLoanOwners { .. }
            | Self::SetLoanAsset { .. }
            | Self::ArchiveAsset { .. }
            | Self::RestoreAsset { .. }
            | Self::ArchiveHolding { .. }
            | Self::RestoreHolding { .. }
            | Self::DeleteHolding { .. }
            | Self::SetHoldingPrice { .. }
            | Self::RemoveHoldingPrice { .. }
            | Self::RemoveHoldingOperation { .. }
            | Self::RestoreHoldingOperation { .. }
            | Self::SetHoldingPlan { .. }
            | Self::SkipHoldingInstallment { .. }
            | Self::ReopenHoldingInstallment { .. } => return,
        };
        if let Some(text) = note {
            capitalize_first_word(text);
        }
    }
}

/// Upper-cases the first letter of `text`'s first word when that word has no
/// capital yet. Leading blanks are kept: the engine trims the note anyway.
fn capitalize_first_word(text: &mut String) {
    let start = text.len() - text.trim_start().len();
    let mut word = text[start..]
        .split_whitespace()
        .next()
        .unwrap_or("")
        .chars();
    let Some(first) = word.next() else {
        return;
    };
    if !first.is_lowercase() || word.any(char::is_uppercase) {
        return;
    }
    let upper: String = first.to_uppercase().collect();
    text.replace_range(start..start + first.len_utf8(), &upper);
}

#[cfg(test)]
mod tests {
    use super::{Command, OwnerShare, Uuid, capitalize_first_word};

    fn owners(list: &[(&str, u32)]) -> Vec<OwnerShare> {
        list.iter()
            .map(|(person, share_bp)| OwnerShare {
                person: (*person).to_string(),
                share_bp: *share_bp,
            })
            .collect()
    }

    /// Every owner of a list is named, and a rename that makes two of them
    /// the same person leaves one entry with both shares.
    #[test]
    fn owners_are_named_and_renamed_merging_the_same_person() {
        let mut command = Command::SetLoanOwners {
            loan_id: Uuid::nil(),
            owners: owners(&[(" anna ", 5_000), ("bea", 3_000), ("", 2_000)]),
        };
        assert_eq!(command.named_people(), vec!["anna", "bea"]);
        assert!(command.rename_person("bea", "anna"));
        assert_eq!(
            command,
            Command::SetLoanOwners {
                loan_id: Uuid::nil(),
                owners: owners(&[(" anna ", 8_000), ("", 2_000)]),
            }
        );
        assert!(!command.rename_person("carla", "anna"));
    }

    fn capitalized(text: &str) -> String {
        let mut text = text.to_string();
        capitalize_first_word(&mut text);
        text
    }

    #[test]
    fn only_an_all_lowercase_first_word_gets_a_capital() {
        assert_eq!(capitalized("farmacia"), "Farmacia");
        assert_eq!(capitalized("hotel Roma"), "Hotel Roma");
        assert_eq!(capitalized("pizza per asporto"), "Pizza per asporto");
        assert_eq!(capitalized("è festa"), "È festa");
        assert_eq!(capitalized("l'ombrello"), "L'ombrello");
        assert_eq!(capitalized("  caffè "), "  Caffè ");
        assert_eq!(capitalized("iPhone 15"), "iPhone 15");
        assert_eq!(capitalized("eBay"), "eBay");
        assert_eq!(capitalized("PAGAMENTO POS"), "PAGAMENTO POS");
        assert_eq!(capitalized("2 caffè"), "2 caffè");
        assert_eq!(capitalized("   "), "   ");
        assert_eq!(capitalized(""), "");
    }
}

/// The non-blank owners of a list, trimmed, in its order.
fn owner_names(owners: &[OwnerShare]) -> Vec<&str> {
    owners
        .iter()
        .filter_map(|owner| explicit_person(Some(&owner.person)))
        .collect()
}

/// Renames every owner named `from` (compared trimmed) to `to`, then merges
/// the entries that now name the same person into the first of them, their
/// shares summed.
fn rename_owner(owners: &mut Vec<OwnerShare>, from: &str, to: &str) -> bool {
    let mut renamed = false;
    for owner in owners.iter_mut() {
        if explicit_person(Some(&owner.person)) == Some(from) {
            owner.person = to.to_string();
            renamed = true;
        }
    }
    if renamed {
        let mut merged: Vec<OwnerShare> = Vec::with_capacity(owners.len());
        for owner in owners.drain(..) {
            match merged
                .iter_mut()
                .find(|kept| kept.person.trim() == owner.person.trim())
            {
                Some(kept) => kept.share_bp = kept.share_bp.saturating_add(owner.share_bp),
                None => merged.push(owner),
            }
        }
        *owners = merged;
    }
    renamed
}

/// The person a command names, trimmed, or `None` when it names nobody (left
/// out or blank): the engine then falls back to its own default.
pub(crate) fn explicit_person(value: Option<&str>) -> Option<&str> {
    value.map(str::trim).filter(|name| !name.is_empty())
}

/// A command addressed to a vault by an author.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct CommandEnvelope {
    /// Client-generated UUID v7; idempotency key and id of what gets created.
    pub id: Uuid,
    pub vault_id: Uuid,
    pub author: String,
    pub command: Command,
}

impl CommandEnvelope {
    /// New envelope with a fresh v7 id.
    #[must_use]
    pub fn new(vault_id: Uuid, author: impl Into<String>, command: Command) -> Self {
        Self {
            id: Uuid::now_v7(),
            vault_id,
            author: author.into(),
            command,
        }
    }

    /// Envelope under an id the caller derived, so that writing the same
    /// thing twice is one command: a statement row, a claim, a replacement.
    #[must_use]
    pub fn with_id(id: Uuid, vault_id: Uuid, author: impl Into<String>, command: Command) -> Self {
        Self {
            id,
            vault_id,
            author: author.into(),
            command,
        }
    }

    /// `CreateVault` envelope: the vault id equals the command id.
    #[must_use]
    pub fn create_vault(
        author: impl Into<String>,
        name: impl Into<String>,
        currency: Currency,
    ) -> Self {
        let id = Uuid::now_v7();
        Self {
            id,
            vault_id: id,
            author: author.into(),
            command: Command::CreateVault {
                name: name.into(),
                currency,
            },
        }
    }
}

/// Outcome of `execute`.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Receipt {
    pub command_id: Uuid,
    /// Position in the vault log.
    pub seq: i64,
    /// Id of the entity created by the command, when any.
    pub result_id: Option<Uuid>,
    /// `true` when the command id was already in the log; nothing was applied.
    pub deduplicated: bool,
}

/// A command as stored in the log.
#[derive(Clone, Debug, PartialEq)]
pub struct CommandRecord {
    pub envelope: CommandEnvelope,
    /// Position in the local log.
    pub seq: i64,
    pub created_at: i64,
    pub result_id: Option<Uuid>,
    /// Position the server gave it; `None` while the command is in the outbox.
    pub server_seq: Option<i64>,
}
