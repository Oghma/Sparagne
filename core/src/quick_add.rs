//! Quick-add, the one-line grammar for entering a transaction, in two stages:
//! [`parse`] turns a line into a [`QuickAdd`] with no database access, then
//! [`Core::resolve_quick_add`] resolves the wallet, flow and person names it
//! carries and produces a [`ResolvedQuickAdd`]. `!persona` names who the row
//! is for when that is not the author (see `person_marker`).
//!
//! ```text
//! [+|-|r] importo  [nota…]  [#categoria]  [@wallet]  [>flusso]  [!persona]  [data]
//! tw> importo @da @a [nota] [data]        transfer between wallets
//! tf> importo >da >a [nota] [data]        transfer between flows
//! ```
//!
//! A word may stand in the sign's place, in Italian or in English and in any
//! case: `rimborso 12 pizza` is `r12 pizza` (see `KIND_WORDS`).
//!
//! A marker takes one word. Part of a name is enough when no other name has
//! it; a name with spaces is written whole with dashes in their place
//! (`@conto-corrente`), and a whole name wins over a longer one that holds it
//! (see `resolve_name`).
//!
//! The amount takes a decimal comma or point, and dots between thousands as
//! the app writes them (`2.448,53`, `1.400`).

use jiff::civil::Date;
use thiserror::Error;
use uuid::Uuid;

use crate::when::scan::{split_numeric, written_year};
use crate::when::{OffsetDateTime, add_days, days_between, ymd};
use crate::{Command, Core, Currency, DomainError, Entry, TransactionKind, parse_typed};

/// Error raised while parsing or resolving a quick-add line.
///
/// Every variant has named fields so the app receives the data, not only a
/// sentence: [`Self::AmbiguousName`] carries the candidates to offer, and
/// [`Self::UnknownName`] the kind and the name that missed. The variants that
/// have nothing else to say carry their rendered `message`, and the wrapped
/// [`DomainError`] crosses as its stable `code` plus its message, because a
/// nested error cannot travel over the FFI.
#[derive(Error, Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum QuickAddError {
    #[error("{message}")]
    EmptyInput { message: String },
    #[error("{message}")]
    MissingAmount { message: String },
    #[error("{message}")]
    InvalidAmount { message: String },
    #[error("{message}")]
    DuplicateMarker { message: String },
    #[error("{message}")]
    MarkerNotAllowed { message: String },
    #[error("{message}")]
    MissingTransferTarget { message: String },
    #[error("{message}")]
    InvalidDate { message: String },
    #[error("{message}")]
    DuplicateDate { message: String },
    #[error("'{name}' is ambiguous among {}", candidates.join(", "))]
    AmbiguousName {
        name: String,
        candidates: Vec<String>,
    },
    #[error("unknown {kind} '{name}'")]
    UnknownName { kind: String, name: String },
    #[error("{message}")]
    SameTarget { message: String },
    #[error("{message}")]
    Domain { code: String, message: String },
}

impl QuickAddError {
    /// Stable snake_case code for clients. A wrapped [`DomainError`] reports
    /// its own code.
    #[must_use]
    pub fn code(&self) -> &str {
        match self {
            Self::EmptyInput { .. } => "empty_input",
            Self::MissingAmount { .. } => "missing_amount",
            Self::InvalidAmount { .. } => "invalid_amount",
            Self::DuplicateMarker { .. } => "duplicate_marker",
            Self::MarkerNotAllowed { .. } => "marker_not_allowed",
            Self::MissingTransferTarget { .. } => "missing_transfer_target",
            Self::InvalidDate { .. } => "invalid_date",
            Self::DuplicateDate { .. } => "duplicate_date",
            Self::AmbiguousName { .. } => "ambiguous_name",
            Self::UnknownName { .. } => "unknown_name",
            Self::SameTarget { .. } => "same_target",
            Self::Domain { code, .. } => code,
        }
    }

    #[must_use]
    pub fn empty_input() -> Self {
        Self::EmptyInput {
            message: "the line is empty".to_string(),
        }
    }

    #[must_use]
    pub fn missing_amount() -> Self {
        Self::MissingAmount {
            message: "the amount must be the first token".to_string(),
        }
    }

    #[must_use]
    pub fn invalid_amount(detail: impl std::fmt::Display) -> Self {
        Self::InvalidAmount {
            message: format!("invalid amount: {detail}"),
        }
    }

    #[must_use]
    pub fn duplicate_marker(marker: char) -> Self {
        Self::DuplicateMarker {
            message: format!("duplicate '{marker}' marker"),
        }
    }

    /// A marker that this line shape does not accept, e.g. `#` on a transfer.
    #[must_use]
    pub fn marker_not_allowed(marker: char) -> Self {
        Self::MarkerNotAllowed {
            message: format!("marker '{marker}' is not allowed here"),
        }
    }

    /// A sign after a word of `KIND_WORDS` that says another kind, e.g.
    /// `entrata -12`.
    #[must_use]
    pub fn sign_against_word(word: &str, sign: char) -> Self {
        Self::MarkerNotAllowed {
            message: format!("'{word}' already says the kind: '{sign}' is not allowed after it"),
        }
    }

    /// A transfer names fewer than two endpoints.
    #[must_use]
    pub fn missing_transfer_target(marker: char) -> Self {
        Self::MissingTransferTarget {
            message: format!("a transfer needs two '{marker}' targets"),
        }
    }

    #[must_use]
    pub fn invalid_date(token: impl std::fmt::Display) -> Self {
        Self::InvalidDate {
            message: format!("invalid date '{token}'"),
        }
    }

    #[must_use]
    pub fn duplicate_date() -> Self {
        Self::DuplicateDate {
            message: "only one date token is allowed".to_string(),
        }
    }

    /// The two endpoints of a transfer resolve to the same entity.
    #[must_use]
    pub fn same_target() -> Self {
        Self::SameTarget {
            message: "the transfer source and target are the same".to_string(),
        }
    }
}

impl From<DomainError> for QuickAddError {
    fn from(err: DomainError) -> Self {
        Self::Domain {
            code: err.code().to_string(),
            message: err.to_string(),
        }
    }
}

impl From<QuickAddError> for DomainError {
    fn from(err: QuickAddError) -> Self {
        DomainError::invalid_command(err.to_string())
    }
}

/// A relative or absolute date token from a quick-add line.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum DateSpec {
    Today,
    Yesterday,
    /// `N` days before today, `N >= 1`.
    DaysAgo(u32),
    /// Day and month, year resolved against a reference date: the latest
    /// occurrence no more than a month after it.
    DayMonth {
        day: u8,
        month: u8,
    },
    Date(Date),
}

impl DateSpec {
    /// Resolves against `today`. `DayMonth` leans on the past, as a ledger
    /// does: the latest occurrence at most 31 days after `today`, among last
    /// year, this year and next year. So `12/03` typed on
    /// 23 September is this March, `31/12` typed on 2 January is last
    /// December, `02/01` typed on 31 December is next January, and `30/10`
    /// typed on 23 September (37 days ahead) is last October. A year where the
    /// date does not exist is skipped (`29/02` typed on 10 March 2029 is 29
    /// February 2028); when no candidate is left, e.g. `31/04`, the token is
    /// an invalid date.
    pub fn resolve(self, today: Date) -> Result<Date, QuickAddError> {
        match self {
            Self::Today => Ok(today),
            Self::Yesterday => today
                .yesterday()
                .map_err(|_| QuickAddError::invalid_date("yesterday")),
            Self::DaysAgo(n) => add_days(today, -i64::from(n))
                .ok_or_else(|| QuickAddError::invalid_date(format!("-{n}d"))),
            Self::DayMonth { day, month } => resolve_day_month(day, month, today),
            Self::Date(date) => Ok(date),
        }
    }
}

/// How many days after today a `DayMonth` may land; further ahead it means the
/// year before.
const DAY_MONTH_DAYS_AHEAD: i64 = 31;

/// `day`/`month` in last year, this year and next year, skipping a year where
/// it does not exist; of those at most [`DAY_MONTH_DAYS_AHEAD`] days after
/// `today`, the latest.
fn resolve_day_month(day: u8, month: u8, today: Date) -> Result<Date, QuickAddError> {
    let year = i64::from(today.year());
    [year - 1, year, year + 1]
        .into_iter()
        .filter_map(|candidate| ymd(candidate, i64::from(month), i64::from(day)))
        .filter(|date| days_between(today, *date) <= DAY_MONTH_DAYS_AHEAD)
        .max()
        .ok_or_else(|| QuickAddError::invalid_date(format!("{day:02}/{month:02}")))
}

/// A parsed quick-add line, before name resolution.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum QuickAdd {
    Entry {
        kind: TransactionKind,
        /// Absolute, `> 0`.
        amount: i64,
        note: Option<String>,
        category: Option<String>,
        wallet: Option<String>,
        flow: Option<String>,
        date: Option<DateSpec>,
        /// The `!name` marker: who the row is for, before resolution.
        #[uniffi(default = None)]
        person: Option<String>,
    },
    TransferWallet {
        amount: i64,
        from: String,
        to: String,
        note: Option<String>,
        date: Option<DateSpec>,
    },
    TransferFlow {
        amount: i64,
        from: String,
        to: String,
        note: Option<String>,
        date: Option<DateSpec>,
    },
}

/// Parses one quick-add line. Pure: no database access.
pub fn parse(input: &str, currency: Currency) -> Result<QuickAdd, QuickAddError> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err(QuickAddError::empty_input());
    }

    if let Some(rest) = strip_ci_prefix(trimmed, "tw>") {
        return parse_transfer(rest, currency, '@');
    }
    if let Some(rest) = strip_ci_prefix(trimmed, "tf>") {
        return parse_transfer(rest, currency, '>');
    }

    let tokens: Vec<&str> = trimmed.split_whitespace().collect();
    let first = tokens[0];
    // The words come before the `r…` prefix, or `rimborso` would be a refund
    // of «imborso».
    let (kind, amount_token, note_start) = if let Some(worded) = kind_word(&tokens, currency)? {
        worded
    } else {
        let (kind, amount) = match first.as_bytes()[0] {
            b'+' => (TransactionKind::Income, &first[1..]),
            b'-' => (TransactionKind::Expense, &first[1..]),
            b'r' | b'R' => (TransactionKind::Refund, &first[1..]),
            _ => (TransactionKind::Expense, first),
        };
        if amount.is_empty() {
            // The sign stands alone, before the amount.
            let next = tokens.get(1).ok_or_else(QuickAddError::missing_amount)?;
            (kind, *next, 2)
        } else {
            (kind, amount, 1)
        }
    };
    let amount = parse_positive_amount(amount_token, currency)?;

    let (mut category, mut wallet, mut flow, mut person) = (None, None, None, None);
    let mut rest = Unmarked::default();
    for token in &tokens[note_start..] {
        let Some((marker, name)) = marked(token) else {
            rest.read(token)?;
            continue;
        };
        let slot = match marker {
            '#' => &mut category,
            '@' => &mut wallet,
            '>' => &mut flow,
            _ => &mut person,
        };
        if slot.replace(name.to_string()).is_some() {
            return Err(QuickAddError::duplicate_marker(marker));
        }
    }

    Ok(QuickAdd::Entry {
        kind,
        amount,
        note: rest.note(),
        category,
        wallet,
        flow,
        date: rest.date,
        person,
    })
}

/// The words that say the kind as a sign does. Transfers have none: a word
/// would not say whether it is between wallets or flows.
const KIND_WORDS: [(&str, TransactionKind); 7] = [
    ("uscita", TransactionKind::Expense),
    ("spesa", TransactionKind::Expense),
    ("expense", TransactionKind::Expense),
    ("entrata", TransactionKind::Income),
    ("income", TransactionKind::Income),
    ("rimborso", TransactionKind::Refund),
    ("refund", TransactionKind::Refund),
];

/// The kind, the amount's token and the index of the token after it, when the
/// line starts with one of [`KIND_WORDS`] and an amount follows. Otherwise
/// `None`, and the line reads as if the words did not exist.
///
/// A sign may still come before the amount, glued or not, if it says the same
/// kind (`entrata +12`); one that says another is an error, not a guess.
fn kind_word<'a>(
    tokens: &[&'a str],
    currency: Currency,
) -> Result<Option<(TransactionKind, &'a str, usize)>, QuickAddError> {
    let [word, next, rest @ ..] = tokens else {
        return Ok(None);
    };
    let Some(&(_, kind)) = KIND_WORDS
        .iter()
        .find(|(known, _)| word.eq_ignore_ascii_case(known))
    else {
        return Ok(None);
    };
    let sign = next.chars().next().filter(|c| matches!(c, '+' | '-'));
    let (amount, note_start) = match (sign, rest) {
        (Some(_), [amount, ..]) if next.len() == 1 => (*amount, 3),
        (Some(_), _) => (&next[1..], 2),
        (None, _) => (*next, 2),
    };
    if parse_typed(amount, currency).is_err() {
        return Ok(None);
    }
    match (sign, kind) {
        (None, _)
        | (Some('+'), TransactionKind::Income)
        | (Some('-'), TransactionKind::Expense) => Ok(Some((kind, amount, note_start))),
        (Some(sign), _) => Err(QuickAddError::sign_against_word(word, sign)),
    }
}

/// Marks the person a row is for: `!elisa`.
const PERSON_MARKER: char = '!';

/// The name of a `!name` token. Only a `!` followed by a letter or a digit
/// counts: a lone `!`, or `!!!`, is an exclamation and stays in the note.
fn person_marker(token: &str) -> Option<&str> {
    let name = token.strip_prefix(PERSON_MARKER)?;
    name.chars()
        .next()
        .is_some_and(char::is_alphanumeric)
        .then_some(name)
}

/// The marker of a token and the name glued to it; a bare marker is note text.
fn marked(token: &str) -> Option<(char, &str)> {
    if let Some(name) = person_marker(token) {
        return Some((PERSON_MARKER, name));
    }
    let marker = token.chars().next().filter(|c| "#@>".contains(*c))?;
    Some((marker, &token[1..])).filter(|(_, name)| !name.is_empty())
}

/// The tokens without a marker: at most one date, and the note.
#[derive(Default)]
struct Unmarked<'a> {
    words: Vec<&'a str>,
    date: Option<DateSpec>,
}

impl<'a> Unmarked<'a> {
    fn read(&mut self, token: &'a str) -> Result<(), QuickAddError> {
        match try_parse_date_token(token) {
            None => self.words.push(token),
            Some(_) if self.date.is_some() => return Err(QuickAddError::duplicate_date()),
            Some(date) => self.date = Some(date?),
        }
        Ok(())
    }

    fn note(&self) -> Option<String> {
        (!self.words.is_empty()).then(|| self.words.join(" "))
    }
}

/// The line after `tw>` or `tf>`; `target` marks its endpoints, `@` or `>`.
/// No other marker fits: a transfer has no category and is always its
/// author's.
fn parse_transfer(line: &str, currency: Currency, target: char) -> Result<QuickAdd, QuickAddError> {
    let mut tokens = line.split_whitespace();
    let amount_token = tokens.next().ok_or_else(QuickAddError::missing_amount)?;
    let amount = parse_positive_amount(amount_token, currency)?;

    let mut targets: Vec<String> = Vec::new();
    let mut rest = Unmarked::default();
    for token in tokens {
        match marked(token) {
            None => rest.read(token)?,
            Some((marker, _)) if marker != target => {
                return Err(QuickAddError::marker_not_allowed(marker));
            }
            Some(_) if targets.len() == 2 => return Err(QuickAddError::duplicate_marker(target)),
            Some((_, name)) => targets.push(name.to_string()),
        }
    }
    let [from, to] = <[String; 2]>::try_from(targets)
        .map_err(|_| QuickAddError::missing_transfer_target(target))?;
    let (note, date) = (rest.note(), rest.date);
    Ok(if target == '@' {
        QuickAdd::TransferWallet {
            amount,
            from,
            to,
            note,
            date,
        }
    } else {
        QuickAdd::TransferFlow {
            amount,
            from,
            to,
            note,
            date,
        }
    })
}

fn parse_positive_amount(token: &str, currency: Currency) -> Result<i64, QuickAddError> {
    let amount = parse_typed(token, currency).map_err(QuickAddError::invalid_amount)?;
    if amount <= 0 {
        return Err(QuickAddError::invalid_amount(
            "amount must be greater than zero",
        ));
    }
    Ok(amount)
}

/// Case-insensitive prefix strip, byte-exact (the prefixes are ASCII).
fn strip_ci_prefix<'a>(s: &'a str, prefix: &str) -> Option<&'a str> {
    let head = s.get(..prefix.len())?;
    head.eq_ignore_ascii_case(prefix)
        .then(|| &s[prefix.len()..])
}

/// Recognizes one of the date token forms. `None` means the token is not
/// shaped like a date and should be treated as note text; `Some(Err(_))`
/// means it is shaped like a date but is not a valid one.
fn try_parse_date_token(token: &str) -> Option<Result<DateSpec, QuickAddError>> {
    let lower = token.to_ascii_lowercase();
    let invalid = || QuickAddError::invalid_date(token);
    match lower.as_str() {
        "oggi" | "today" => return Some(Ok(DateSpec::Today)),
        "ieri" | "yesterday" => return Some(Ok(DateSpec::Yesterday)),
        _ => {}
    }
    if let Some(digits) = lower.strip_prefix('-').and_then(|s| s.strip_suffix('d'))
        && !digits.is_empty()
        && digits.bytes().all(|b| b.is_ascii_digit())
    {
        let days = digits.parse().ok().filter(|n| *n >= 1);
        return Some(days.map(DateSpec::DaysAgo).ok_or_else(invalid));
    }
    if let Some([year, month, day]) = split_numeric(token, '-').as_deref()
        && year.len() == 4
    {
        return Some(full_date(year, month, day).ok_or_else(invalid));
    }
    match split_numeric(token, '/')?.as_slice() {
        [day, month] => {
            let parts = day.parse().ok().zip(month.parse().ok());
            let spec = parts.map(|(day, month)| DateSpec::DayMonth { day, month });
            Some(spec.ok_or_else(invalid))
        }
        [day, month, year] => Some(full_date(year, month, day).ok_or_else(invalid)),
        _ => None,
    }
}

/// A full date from its all-digit parts, the year read by [`written_year`].
fn full_date(year: &str, month: &str, day: &str) -> Option<DateSpec> {
    let year = written_year(year)?;
    ymd(year, month.parse().ok()?, day.parse().ok()?).map(DateSpec::Date)
}

/// The day a text on its own means, for a field that takes nothing else;
/// `None` when it means none. It reads every date a line does, the same way.
///
/// `month` is any day of the month a grid has on screen, and with one:
///
/// - a number alone is a day of that month (`29`);
/// - a day and month are of its year (`29/8`), where a line, which has no
///   month to go by, leans on the past ([`DateSpec::resolve`]);
/// - the numbers may be apart by anything (`29.8`, `29-8-2026`, `29 8`),
///   which on a line may be a note.
pub(crate) fn read_day(text: &str, month: Option<Date>, today: Date) -> Option<Date> {
    let text = text.trim();
    let token = try_parse_date_token(text);
    let Some(shown) = month else {
        return token?.ok()?.resolve(today).ok();
    };
    let year = i64::from(shown.year());
    let spec = if let Some(spec) = token {
        spec.ok()?
    } else {
        let parts: Vec<&str> = text
            .split(|c: char| !c.is_alphanumeric())
            .filter(|part| !part.is_empty())
            .collect();
        if let [day] = parts.as_slice()
            && let Ok(day) = day.parse()
        {
            return ymd(year, shown.month().into(), day);
        }
        try_parse_date_token(&parts.join("/"))?.ok()?
    };
    match spec {
        DateSpec::DayMonth { day, month } => ymd(year, month.into(), day.into()),
        spec => spec.resolve(today).ok(),
    }
}

/// Sticky/last-used entities used when a quick-add line names no wallet or
/// flow.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct QuickAddDefaults {
    #[uniffi(default = None)]
    pub wallet_id: Option<Uuid>,
    #[uniffi(default = None)]
    pub flow_id: Option<Uuid>,
}

/// A resolved quick-add line: the command to execute plus the entities its
/// names resolved to.
///
/// The ids are the ones the command carries, handed over separately so the app
/// does not have to take the command apart to learn what the line meant (for
/// instance to keep the wallet and flow as sticky defaults). Entries fill
/// `wallet_id` and `flow_id`; transfers fill `from_id` and `to_id` with the
/// source and the destination, both wallets or both flows depending on the
/// kind.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ResolvedQuickAdd {
    pub command: Command,
    pub wallet_id: Option<Uuid>,
    pub flow_id: Option<Uuid>,
    pub from_id: Option<Uuid>,
    pub to_id: Option<Uuid>,
}

impl Core {
    /// Resolves a parsed quick-add line against `vault_id`'s active wallets
    /// and flows and against `people`, and builds the [`Command`] to execute,
    /// together with the ids the line resolved to.
    ///
    /// `people` are the names the app lets a row be for (the vault's members
    /// once it syncs); the core has no list of its own, since membership
    /// lives on the server. A `!name` resolves among them the way a wallet
    /// does, and the command carries the full name it matched.
    pub fn resolve_quick_add(
        &self,
        vault_id: Uuid,
        parsed: &QuickAdd,
        now: OffsetDateTime,
        defaults: &QuickAddDefaults,
        people: &[String],
    ) -> Result<ResolvedQuickAdd, QuickAddError> {
        let snapshot = self.snapshot(vault_id)?;
        let wallets: Vec<(Uuid, &str)> = snapshot
            .wallets
            .iter()
            .filter(|w| !w.archived)
            .map(|w| (w.id, w.name.as_str()))
            .collect();
        let flows: Vec<(Uuid, &str)> = snapshot
            .flows
            .iter()
            .filter(|f| !f.archived)
            .map(|f| (f.id, f.name.as_str()))
            .collect();

        match parsed {
            QuickAdd::Entry {
                kind,
                amount,
                note,
                category,
                wallet,
                flow,
                date,
                person,
            } => {
                let person = person
                    .as_deref()
                    .map(|name| resolve_person(people, name))
                    .transpose()?;
                let wallet_id = match wallet {
                    Some(name) => Some(resolve_name(&wallets, name, "wallet")?),
                    None => defaults.wallet_id,
                };
                let flow_id = match flow {
                    Some(name) => Some(resolve_name(&flows, name, "flow")?),
                    None => defaults.flow_id,
                };
                let entry = Entry {
                    amount: *amount,
                    wallet_id,
                    flow_id,
                    category: category.clone(),
                    note: note.clone(),
                    occurred_at: resolve_occurred_at(date, now)?,
                    person,
                };
                Ok(ResolvedQuickAdd {
                    command: entry_command(*kind, entry)?,
                    wallet_id,
                    flow_id,
                    from_id: None,
                    to_id: None,
                })
            }
            QuickAdd::TransferWallet {
                amount,
                from,
                to,
                note,
                date,
            } => {
                let (from_id, to_id) = resolve_endpoints(&wallets, from, to, "wallet")?;
                let command = Command::TransferWallet {
                    amount: *amount,
                    from_wallet_id: from_id,
                    to_wallet_id: to_id,
                    note: note.clone(),
                    occurred_at: resolve_occurred_at(date, now)?,
                };
                Ok(resolved_transfer(command, from_id, to_id))
            }
            QuickAdd::TransferFlow {
                amount,
                from,
                to,
                note,
                date,
            } => {
                let (from_id, to_id) = resolve_endpoints(&flows, from, to, "flow")?;
                let command = Command::TransferFlow {
                    amount: *amount,
                    from_flow_id: from_id,
                    to_flow_id: to_id,
                    note: note.clone(),
                    occurred_at: resolve_occurred_at(date, now)?,
                };
                Ok(resolved_transfer(command, from_id, to_id))
            }
        }
    }
}

/// The command that records `entry` as a `kind`.
fn entry_command(kind: TransactionKind, entry: Entry) -> Result<Command, DomainError> {
    match kind {
        TransactionKind::Income => Ok(Command::Income(entry)),
        TransactionKind::Expense => Ok(Command::Expense(entry)),
        TransactionKind::Refund => Ok(Command::Refund(entry)),
        TransactionKind::TransferWallet | TransactionKind::TransferFlow => Err(
            DomainError::invalid_command("a quick-add entry cannot be a transfer"),
        ),
    }
}

/// The source and the destination of a transfer, which must differ.
fn resolve_endpoints(
    targets: &[(Uuid, &str)],
    from: &str,
    to: &str,
    kind: &'static str,
) -> Result<(Uuid, Uuid), QuickAddError> {
    let from_id = resolve_name(targets, from, kind)?;
    let to_id = resolve_name(targets, to, kind)?;
    if from_id == to_id {
        return Err(QuickAddError::same_target());
    }
    Ok((from_id, to_id))
}

fn resolved_transfer(command: Command, from_id: Uuid, to_id: Uuid) -> ResolvedQuickAdd {
    ResolvedQuickAdd {
        command,
        wallet_id: None,
        flow_id: None,
        from_id: Some(from_id),
        to_id: Some(to_id),
    }
}

/// `now` with its date replaced by the resolved `date` token, keeping the
/// wall-clock time and offset; `now` unchanged when there is no token.
fn resolve_occurred_at(
    date: &Option<DateSpec>,
    now: OffsetDateTime,
) -> Result<OffsetDateTime, QuickAddError> {
    let Some(spec) = date else {
        return Ok(now);
    };
    let resolved_date = spec.resolve(now.local_date())?;
    let local = resolved_date.to_datetime(now.local_time());
    OffsetDateTime::from_local(local, now.offset_seconds())
        .ok_or_else(|| QuickAddError::invalid_date("ambiguous local time"))
}

/// The person `query` names among `people`, as [`resolve_name`] matches a
/// wallet. Blank names and repeats in the list are ignored, so a caller that
/// merges several sources does not make a name ambiguous with itself.
///
/// A logged-out vault can know one person under two spellings, the local
/// name "Matteo" and the username "matteo" its synced rows carry. Matching
/// ignores case, so the two would tie on every query and no choice could
/// break the tie. The name exactly as typed wins first. Otherwise the
/// spellings that differ only in case count as one, the lowercase one when
/// there is one, since usernames are lowercase and that is the name the
/// server knows.
fn resolve_person(people: &[String], query: &str) -> Result<String, QuickAddError> {
    let names = people.iter().map(|p| p.trim()).filter(|p| !p.is_empty());
    if let Some(exact) = names.clone().find(|name| *name == query) {
        return Ok(exact.to_string());
    }
    let mut candidates: Vec<(&str, &str)> = Vec::new();
    for name in names {
        let folded = name.to_lowercase();
        match candidates
            .iter_mut()
            .find(|(known, _)| known.to_lowercase() == folded)
        {
            Some(slot) if name == folded => *slot = (name, name),
            Some(_) => {}
            None => candidates.push((name, name)),
        }
    }
    resolve_name(&candidates, query, "person").map(str::to_string)
}

/// The one of `names` that `text`, the word after a marker, finds as a line
/// would; `None` when it finds none or several.
pub(crate) fn match_name(text: &str, names: &[String]) -> Option<String> {
    let candidates: Vec<(&str, &str)> = names.iter().map(|n| (n.as_str(), n.as_str())).collect();
    resolve_name(&candidates, text, "name")
        .ok()
        .map(str::to_string)
}

/// `text` with one space for every run of spaces and dashes.
fn undashed(text: &str) -> String {
    let words = text.split(|c: char| c == '-' || c.is_whitespace());
    words
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Matches `query`, one word, case-insensitively against `candidates`. The
/// first of these any name meets decides, and only one may meet it: the name
/// is the query, starts with it, holds it. `T` is what a match yields: an id
/// for wallets and flows, the name itself for people.
///
/// A dash stands for a space or for itself: `conto-corrente` is «Conto
/// corrente». The whole name so written comes right after the name as is,
/// ahead of any longer one, so «Conto corrente» can be named beside «Conto
/// corrente 2» and even beside «Conto-corrente 2»; a part of a name comes
/// after the parts read as they are. An underscore stands for a space too,
/// only in a whole name, which tells «Conto corrente» from a
/// «Conto-corrente».
fn resolve_name<T: Copy>(
    candidates: &[(T, &str)],
    query: &str,
    kind: &'static str,
) -> Result<T, QuickAddError> {
    let query_lower = query.to_lowercase();
    let query_lower = query_lower.as_str();
    let underscored = query_lower.replace('_', " ");
    let dashed = query_lower.contains('-').then(|| undashed(query_lower));
    let dashed = dashed.as_deref().filter(|words| !words.is_empty());
    let tiers: [&dyn Fn(&str) -> bool; 7] = [
        &|name| name == query_lower,
        &|name| name == underscored,
        &|name| dashed.is_some_and(|words| undashed(name) == words),
        &|name| name.starts_with(query_lower),
        &|name| name.contains(query_lower),
        &|name| dashed.is_some_and(|words| undashed(name).starts_with(words)),
        &|name| dashed.is_some_and(|words| undashed(name).contains(words)),
    ];
    let best = tiers
        .iter()
        .map(|fits| {
            let mut tier = candidates.to_vec();
            tier.retain(|(_, name)| fits(&name.to_lowercase()));
            tier
        })
        .find(|tier| !tier.is_empty())
        .unwrap_or_default();

    match best.as_slice() {
        [] => Err(QuickAddError::UnknownName {
            kind: kind.to_string(),
            name: query.to_string(),
        }),
        [(id, _)] => Ok(*id),
        many => Err(QuickAddError::AmbiguousName {
            name: query.to_string(),
            candidates: many.iter().map(|(_, name)| (*name).to_string()).collect(),
        }),
    }
}

#[cfg(test)]
mod tests;
