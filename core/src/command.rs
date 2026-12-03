//! Commands: the only way to change a vault.

use chrono::{DateTime, FixedOffset};
use jiff::civil::Date;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    Currency, FlowMode,
    allocation::{AllocationLine, AllocationMove, AllocationPlanPatch},
    loan::{LoanEvent, LoanPatch, LoanTerms},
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
    pub occurred_at: DateTime<FixedOffset>,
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
        occurred_at: DateTime<FixedOffset>,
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
        occurred_at: DateTime<FixedOffset>,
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
        occurred_at: DateTime<FixedOffset>,
    },
    TransferFlow {
        amount: i64,
        from_flow_id: Uuid,
        to_flow_id: Uuid,
        note: Option<String>,
        occurred_at: DateTime<FixedOffset>,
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

    /// A template that the user materializes period by period. Only
    /// `Income` and `Expense` kinds. The template id is the command id.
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
        occurred_at: DateTime<FixedOffset>,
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
        occurred_at: DateTime<FixedOffset>,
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

    /// A loan or a mortgage; its id is the command id. `recurring_id` links
    /// the expense template that records its installments: an active expense
    /// template of the vault that no other loan links.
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
    /// Links the loan to an expense template, or unlinks it with `None`.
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
    RemoveLoanEvent {
        loan_id: Uuid,
        event_id: Uuid,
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
    pub occurred_at: Option<DateTime<FixedOffset>>,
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
    }
}

impl Command {
    /// Tag stored in `commands.kind`.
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
        }
    }

    /// When the user says it happened, for transaction-like commands.
    #[must_use]
    pub fn occurred_at(&self) -> Option<DateTime<FixedOffset>> {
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
            | Self::RemoveLoanEvent { .. } => None,
        }
    }

    /// Every person or owner the command names, trimmed: the names a server
    /// checks against the members of the vault. A blank one stands for the
    /// author and is left out, so a command that only relies on the author
    /// names nobody.
    #[must_use]
    pub fn named_people(&self) -> Vec<&str> {
        let named = match self {
            Self::Income(e) | Self::Expense(e) | Self::Refund(e) => &e.person,
            Self::CreateRecurring { owner, .. } => owner,
            Self::ExecuteRecurring { person, .. } => person,
            Self::UpdateTransaction { patch, .. } => &patch.person,
            Self::UpdateRecurring { patch, .. } => &patch.owner,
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
            | Self::TransferWallet { .. }
            | Self::TransferFlow { .. }
            | Self::VoidTransaction { .. }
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
            | Self::RemoveLoanEvent { .. } => return Vec::new(),
        };
        explicit_person(named.as_deref()).into_iter().collect()
    }

    /// Renames the person or owner the command names as `from` (compared
    /// trimmed) to `to`, and reports whether it did. A blank one stands for
    /// the author and is left alone: it follows the author by itself.
    pub fn rename_person(&mut self, from: &str, to: &str) -> bool {
        let slot = match self {
            Self::Income(e) | Self::Expense(e) | Self::Refund(e) => &mut e.person,
            Self::CreateRecurring { owner, .. } => owner,
            Self::ExecuteRecurring { person, .. } => person,
            Self::UpdateTransaction { patch, .. } => &mut patch.person,
            Self::UpdateRecurring { patch, .. } => &mut patch.owner,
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
            | Self::TransferWallet { .. }
            | Self::TransferFlow { .. }
            | Self::VoidTransaction { .. }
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
            | Self::RemoveLoanEvent { .. } => return false,
        };
        if explicit_person(slot.as_deref()) != Some(from) {
            return false;
        }
        *slot = Some(to.to_string());
        true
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
            | Self::RemoveLoanEvent { .. } => return,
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
    use super::capitalize_first_word;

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
