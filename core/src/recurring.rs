//! Recurring templates: schedule types and period arithmetic. A template fires
//! on the *period dates* of its [`Schedule`]; nothing is ever materialized
//! automatically: the app lists the due periods with `Core::pending_recurring`
//! and the user executes or skips each one with a command.

use jiff::civil::Date;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::when::{add_days, days_between};
use crate::{DomainError, Result, TransactionKind, store::str_enum};

/// Rhythm of a recurring template.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "unit", rename_all = "snake_case")]
pub enum Frequency {
    Daily,
    /// `weekday` is ISO: Monday = 1 ... Sunday = 7.
    Weekly {
        weekday: u8,
    },
    /// `day` 1..=31, clamped to the last day of shorter months.
    Monthly {
        day: u8,
    },
    /// `month` 1..=12, `day` 1..=31 clamped to the month's length.
    Yearly {
        month: u8,
        day: u8,
    },
}

/// When a template fires: every `interval` units of `frequency`, starting
/// from the first matching date on or after `start_date`, up to and including
/// `end_date`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct Schedule {
    pub frequency: Frequency,
    /// `>= 1`.
    pub interval: u32,
    #[serde(with = "crate::when::serde_date")]
    pub start_date: Date,
    #[serde(default, with = "crate::when::serde_date::option")]
    pub end_date: Option<Date>,
}

impl Schedule {
    /// Structural check. Days beyond a month's length are legal: they are
    /// clamped, month by month, from the originally requested day.
    pub fn validate(&self) -> Result<()> {
        if self.interval < 1 {
            return Err(DomainError::invalid_command("interval must be >= 1"));
        }
        match self.frequency {
            Frequency::Daily => {}
            Frequency::Weekly { weekday } => {
                if !(1..=7).contains(&weekday) {
                    return Err(DomainError::invalid_command("weekday must be 1..=7"));
                }
            }
            Frequency::Monthly { day } => {
                if !(1..=31).contains(&day) {
                    return Err(DomainError::invalid_command("day of month must be 1..=31"));
                }
            }
            Frequency::Yearly { month, day } => {
                if !(1..=12).contains(&month) {
                    return Err(DomainError::invalid_command("month must be 1..=12"));
                }
                if !(1..=31).contains(&day) {
                    return Err(DomainError::invalid_command("day of month must be 1..=31"));
                }
            }
        }
        if let Some(end) = self.end_date
            && end < self.start_date
        {
            return Err(DomainError::invalid_command(
                "end_date must be >= start_date",
            ));
        }
        Ok(())
    }

    /// First date on or after `start_date` matching the frequency, ignoring
    /// `end_date`. `None` when the schedule is malformed or out of range.
    #[must_use]
    pub fn first_occurrence(&self) -> Option<Date> {
        let start = self.start_date;
        match self.frequency {
            Frequency::Daily => Some(start),
            Frequency::Weekly { weekday } => {
                if !(1..=7).contains(&weekday) {
                    return None;
                }
                let current = i64::from(start.weekday().to_monday_one_offset());
                let ahead = (i64::from(weekday) - current).rem_euclid(7);
                add_days(start, ahead)
            }
            Frequency::Monthly { day } => {
                let candidate = clamped(start.year().into(), month_of(start), day)?;
                if candidate >= start {
                    return Some(candidate);
                }
                let (year, month) = next_month(start.year().into(), month_of(start))?;
                clamped(year, month, day)
            }
            Frequency::Yearly { month, day } => {
                let candidate = clamped(start.year().into(), u32::from(month), day)?;
                if candidate >= start {
                    return Some(candidate);
                }
                clamped(
                    i32::from(start.year()).checked_add(1)?,
                    u32::from(month),
                    day,
                )
            }
        }
    }

    /// Every period date of the schedule, ascending. Bounded by `end_date`
    /// when set, otherwise unbounded: callers stop it themselves.
    pub fn occurrences(&self) -> impl Iterator<Item = Date> {
        Occurrences {
            schedule: *self,
            first: self.first_occurrence(),
            index: 0,
            done: self.validate().is_err(),
        }
    }

    /// The first `limit` period dates on or after `from`, ascending. Meant
    /// for previews of a template that may not be saved yet, so the schedule
    /// is validated like `CreateRecurring` does it; `end_date` still bounds
    /// the list. Without an `end_date` the list is as long as `limit`, so a
    /// caller reachable from outside the crate must cap it (the FFI export
    /// does).
    pub fn occurrences_from(&self, from: Date, limit: usize) -> Result<Vec<Date>> {
        self.validate()?;
        Ok(self
            .occurrences()
            .skip_while(|d| *d < from)
            .take(limit)
            .collect())
    }

    /// All period dates up to and including `min(today, end_date)`.
    #[must_use]
    pub fn due_until(&self, today: Date) -> Vec<Date> {
        let limit = match self.end_date {
            Some(end) => end.min(today),
            None => today,
        };
        self.occurrences().take_while(|d| *d <= limit).collect()
    }

    /// Whether `date` is one of the period dates.
    #[must_use]
    pub fn is_occurrence(&self, date: Date) -> bool {
        if self.validate().is_err() || date < self.start_date {
            return false;
        }
        if self.end_date.is_some_and(|end| date > end) {
            return false;
        }
        let Some(first) = self.first_occurrence() else {
            return false;
        };
        if date < first {
            return false;
        }
        let interval = i64::from(self.interval);
        let steps = match self.frequency {
            Frequency::Daily => days_between(first, date) / interval,
            Frequency::Weekly { .. } => days_between(first, date) / (interval * 7),
            Frequency::Monthly { .. } => {
                let months = (i64::from(date.year()) - i64::from(first.year())) * 12
                    + i64::from(date.month())
                    - i64::from(first.month());
                months / interval
            }
            Frequency::Yearly { .. } => {
                (i64::from(date.year()) - i64::from(first.year())) / interval
            }
        };
        u64::try_from(steps)
            .ok()
            .and_then(|n| self.nth(first, n))
            .is_some_and(|found| found == date)
    }

    /// Period date `n` steps after `first`. The day of month is re-clamped
    /// from the originally requested day at every step, so a monthly 31 gives
    /// Jan 31, Feb 28, Mar 31 instead of drifting to 28.
    fn nth(&self, first: Date, n: u64) -> Option<Date> {
        let step = i64::from(self.interval).checked_mul(i64::try_from(n).ok()?)?;
        match self.frequency {
            Frequency::Daily => add_days(first, step),
            Frequency::Weekly { .. } => add_days(first, step.checked_mul(7)?),
            Frequency::Monthly { day } => {
                let total = i64::from(first.year())
                    .checked_mul(12)?
                    .checked_add(i64::from(first.month()) - 1)?
                    .checked_add(step)?;
                let year = i32::try_from(total.div_euclid(12)).ok()?;
                let month = u32::try_from(total.rem_euclid(12) + 1).ok()?;
                clamped(year, month, day)
            }
            Frequency::Yearly { month, day } => {
                let year = i32::try_from(i64::from(first.year()).checked_add(step)?).ok()?;
                clamped(year, u32::from(month), day)
            }
        }
    }
}

/// Iterator behind [`Schedule::occurrences`].
struct Occurrences {
    schedule: Schedule,
    first: Option<Date>,
    index: u64,
    done: bool,
}

impl Iterator for Occurrences {
    type Item = Date;

    fn next(&mut self) -> Option<Date> {
        if self.done {
            return None;
        }
        let first = self.first?;
        let next = self.schedule.nth(first, self.index);
        let Some(date) = next.filter(|d| self.schedule.end_date.is_none_or(|end| *d <= end)) else {
            self.done = true;
            return None;
        };
        match self.index.checked_add(1) {
            Some(next) => self.index = next,
            None => self.done = true,
        }
        Some(date)
    }
}

/// `day` clamped to the length of `month`, as a date.
fn clamped(year: i32, month: u32, day: u8) -> Option<Date> {
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    let year = i16::try_from(year).ok()?;
    let month = i8::try_from(month).ok()?;
    let first = Date::new(year, month, 1).ok()?;
    let day = i8::try_from(day).ok()?.min(first.days_in_month());
    Date::new(year, month, day).ok()
}

/// The month of `date`, 1..=12.
fn month_of(date: Date) -> u32 {
    date.month().unsigned_abs().into()
}

fn next_month(year: i32, month: u32) -> Option<(i32, u32)> {
    match month {
        1..=11 => Some((year, month + 1)),
        12 => Some((year.checked_add(1)?, 1)),
        _ => None,
    }
}

/// A recurring template as the UI sees it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct RecurringView {
    pub id: Uuid,
    /// `Income`, `Expense`, `Refund` or `TransferWallet`.
    pub kind: TransactionKind,
    /// Absolute, `> 0`.
    pub amount: i64,
    /// `None` = the only active wallet at execution time.
    pub wallet_id: Option<Uuid>,
    /// `None` = Unallocated.
    pub flow_id: Option<Uuid>,
    /// Free text, resolved at execution time.
    pub category: Option<String>,
    pub note: Option<String>,
    pub schedule: Schedule,
    pub enabled: bool,
    pub archived: bool,
    /// Whose template it is: who created it, unless a command named someone
    /// else. The app executes it with this person.
    pub owner: String,
    /// A transfer's destination wallet; `None` for an entry.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub to_wallet_id: Option<Uuid>,
}

/// A template with the period dates still waiting for a decision.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct PendingRecurring {
    pub template: RecurringView,
    /// Ascending, oldest missed period first; never empty.
    pub due: Vec<Date>,
}

/// How a period was handled.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum RunOutcome {
    Executed,
    Skipped,
}

// `recurring_runs.outcome` and `allocation_runs.outcome`.
str_enum!(RunOutcome {
    Executed => "executed",
    Skipped => "skipped",
});

/// One handled period of a template.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct RecurringRunView {
    #[serde(with = "crate::when::serde_date")]
    pub period_date: Date,
    pub outcome: RunOutcome,
    /// Set only when the outcome is `Executed`.
    pub transaction_id: Option<Uuid>,
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;

    fn date(y: i16, m: i8, d: i8) -> Date {
        Date::new(y, m, d).unwrap()
    }

    fn schedule(frequency: Frequency, interval: u32, start: Date) -> Schedule {
        Schedule {
            frequency,
            interval,
            start_date: start,
            end_date: None,
        }
    }

    fn take(s: &Schedule, n: usize) -> Vec<Date> {
        s.occurrences().take(n).collect()
    }

    #[test]
    fn daily_with_interval() {
        let s = schedule(Frequency::Daily, 3, date(2026, 1, 1));
        assert_eq!(
            take(&s, 4),
            vec![
                date(2026, 1, 1),
                date(2026, 1, 4),
                date(2026, 1, 7),
                date(2026, 1, 10)
            ]
        );
        assert!(s.is_occurrence(date(2026, 1, 7)));
        assert!(!s.is_occurrence(date(2026, 1, 8)));
        assert!(!s.is_occurrence(date(2025, 12, 29)));
    }

    #[test]
    fn daily_every_day() {
        let s = schedule(Frequency::Daily, 1, date(2026, 2, 27));
        assert_eq!(
            take(&s, 3),
            vec![date(2026, 2, 27), date(2026, 2, 28), date(2026, 3, 1)]
        );
    }

    #[test]
    fn weekly_aligns_to_the_weekday() {
        // 2026-01-01 is a Thursday; Monday = 1.
        let s = schedule(Frequency::Weekly { weekday: 1 }, 1, date(2026, 1, 1));
        assert_eq!(
            take(&s, 3),
            vec![date(2026, 1, 5), date(2026, 1, 12), date(2026, 1, 19)]
        );
        assert!(!s.is_occurrence(date(2026, 1, 1)));
        assert!(s.is_occurrence(date(2026, 1, 12)));

        // A start already on the target weekday fires that same day.
        let same = schedule(Frequency::Weekly { weekday: 4 }, 2, date(2026, 1, 1));
        assert_eq!(
            take(&same, 3),
            vec![date(2026, 1, 1), date(2026, 1, 15), date(2026, 1, 29)]
        );
        assert!(!same.is_occurrence(date(2026, 1, 8)));
    }

    #[test]
    fn monthly_starts_next_month_when_the_day_has_passed() {
        let s = schedule(Frequency::Monthly { day: 15 }, 1, date(2026, 1, 20));
        assert_eq!(take(&s, 2), vec![date(2026, 2, 15), date(2026, 3, 15)]);

        // The day of the start date itself counts.
        let today = schedule(Frequency::Monthly { day: 20 }, 1, date(2026, 1, 20));
        assert_eq!(take(&today, 1), vec![date(2026, 1, 20)]);
    }

    #[test]
    fn monthly_with_interval_crosses_the_year() {
        let s = schedule(Frequency::Monthly { day: 10 }, 5, date(2026, 10, 1));
        assert_eq!(
            take(&s, 3),
            vec![date(2026, 10, 10), date(2027, 3, 10), date(2027, 8, 10)]
        );
    }

    #[test]
    fn yearly_starts_next_year_when_the_date_has_passed() {
        let s = schedule(Frequency::Yearly { month: 3, day: 1 }, 2, date(2026, 6, 1));
        assert_eq!(take(&s, 2), vec![date(2027, 3, 1), date(2029, 3, 1)]);
    }

    #[test]
    fn due_until_stops_at_today_and_at_end_date() {
        let s = Schedule {
            frequency: Frequency::Daily,
            interval: 1,
            start_date: date(2026, 1, 1),
            end_date: Some(date(2026, 1, 3)),
        };
        assert_eq!(
            s.due_until(date(2026, 1, 2)),
            vec![date(2026, 1, 1), date(2026, 1, 2)]
        );
        assert_eq!(
            s.due_until(date(2026, 5, 1)),
            vec![date(2026, 1, 1), date(2026, 1, 2), date(2026, 1, 3)]
        );
        assert!(s.due_until(date(2025, 12, 31)).is_empty());
        assert!(!s.is_occurrence(date(2026, 1, 4)));
    }

    #[test]
    fn is_occurrence_agrees_with_the_iterator() {
        let schedules = [
            schedule(Frequency::Daily, 2, date(2026, 1, 1)),
            schedule(Frequency::Weekly { weekday: 7 }, 3, date(2026, 1, 1)),
            schedule(Frequency::Monthly { day: 30 }, 2, date(2026, 1, 5)),
            schedule(Frequency::Monthly { day: 31 }, 1, date(2026, 1, 1)),
            schedule(
                Frequency::Yearly { month: 12, day: 31 },
                1,
                date(2026, 1, 1),
            ),
            schedule(Frequency::Yearly { month: 2, day: 29 }, 1, date(2024, 1, 1)),
        ];
        for s in schedules {
            let expected: Vec<_> = s.occurrences().take(30).collect();
            let last = expected.last().copied().unwrap();
            let mut day = s.start_date;
            while day <= last {
                assert_eq!(
                    s.is_occurrence(day),
                    expected.contains(&day),
                    "{:?} on {day}",
                    s.frequency
                );
                day = day.tomorrow().unwrap();
            }
        }
    }

    #[test]
    fn validation_rejects_malformed_schedules() {
        let bad = [
            schedule(Frequency::Daily, 0, date(2026, 1, 1)),
            schedule(Frequency::Weekly { weekday: 0 }, 1, date(2026, 1, 1)),
            schedule(Frequency::Weekly { weekday: 8 }, 1, date(2026, 1, 1)),
            schedule(Frequency::Monthly { day: 0 }, 1, date(2026, 1, 1)),
            schedule(Frequency::Monthly { day: 32 }, 1, date(2026, 1, 1)),
            schedule(Frequency::Yearly { month: 0, day: 1 }, 1, date(2026, 1, 1)),
            schedule(Frequency::Yearly { month: 13, day: 1 }, 1, date(2026, 1, 1)),
            schedule(Frequency::Yearly { month: 1, day: 32 }, 1, date(2026, 1, 1)),
            Schedule {
                frequency: Frequency::Daily,
                interval: 1,
                start_date: date(2026, 1, 2),
                end_date: Some(date(2026, 1, 1)),
            },
        ];
        for s in bad {
            assert!(
                matches!(s.validate(), Err(DomainError::InvalidCommand(_))),
                "{s:?} should be invalid"
            );
            assert!(s.occurrences().next().is_none(), "{s:?} should be empty");
            assert!(!s.is_occurrence(s.start_date));
        }
        let ok = Schedule {
            frequency: Frequency::Monthly { day: 31 },
            interval: 1,
            start_date: date(2026, 1, 1),
            end_date: Some(date(2026, 1, 1)),
        };
        assert!(ok.validate().is_ok());
    }

    #[test]
    fn schedule_round_trips_through_json() {
        let s = Schedule {
            frequency: Frequency::Yearly { month: 2, day: 29 },
            interval: 1,
            start_date: date(2026, 1, 1),
            end_date: Some(date(2030, 1, 1)),
        };
        let json = serde_json::to_string(&s).unwrap();
        assert!(json.contains("\"start_date\":\"2026-01-01\""));
        assert_eq!(serde_json::from_str::<Schedule>(&json).unwrap(), s);
    }
}
