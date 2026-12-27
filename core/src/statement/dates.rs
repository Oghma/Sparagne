//! Statement dates, turned into the instant and offset a transaction keeps.
//!
//! A UTC instant is shown in the user's timezone; a written offset is kept as
//! it is; a local time without an offset is read in the user's timezone; a
//! date without a time is placed at local noon, far from both midnights, so
//! the accounting day never shifts.
//!
//! Patterns are read as chrono read them ([`strptime`]); timezones come from
//! jiff's bundled tz database.

use jiff::civil::{Date, DateTime, Time};
use jiff::tz::{AmbiguousOffset, Offset, TimeZone};
use jiff::{Timestamp, ToSpan as _};

use super::StatementDateFormat;
use super::strptime::{self, Local, WithOffset};
use crate::when::scan::split_numeric;
use crate::when::{OffsetDateTime, date_text, ymd};

/// Offset date-times [`StatementDateFormat::IsoDateTime`] reads besides
/// RFC 3339.
const OFFSET_FORMATS: [&str; 4] = [
    "%Y-%m-%dT%H:%M:%S%.f%:z",
    "%Y-%m-%d %H:%M:%S%.f%:z",
    "%Y-%m-%dT%H:%M:%S%.f%z",
    "%Y-%m-%d %H:%M:%S%.f%z",
];

/// Date-times without an offset.
const LOCAL_FORMATS: [&str; 4] = [
    "%Y-%m-%dT%H:%M:%S%.f",
    "%Y-%m-%d %H:%M:%S%.f",
    "%Y-%m-%dT%H:%M",
    "%Y-%m-%d %H:%M",
];

/// Where a date without a time is placed.
const NOON: Time = Time::constant(12, 0, 0, 0);

/// The timezone named `name` (`Europe/Rome`), spelled as the tz database
/// spells it: the case must match, as it had to before.
pub(super) fn time_zone(name: &str) -> Option<TimeZone> {
    TimeZone::get(name)
        .ok()
        .filter(|tz| tz.iana_name() == Some(name))
}

/// A date of the statement.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct StatementDate {
    /// When the transaction happened, with the offset it keeps.
    pub at: OffsetDateTime,
    /// What the file says, for the row's id: the UTC instant when the text
    /// fixes one (`2026-09-16T08:54:40Z`), else the wall-clock time
    /// (`2026-09-16T10:54:40`) or the date (`2026-09-16`). It does not depend
    /// on the timezone of the import, so importing the same file from another
    /// timezone still finds the rows already imported.
    pub stamp: String,
}

/// An instant; `leap` when the text said `:60` (kept as `:59`).
#[derive(Clone, Copy)]
struct Instant {
    timestamp: Timestamp,
    leap: bool,
}

/// What the text of a date fixes.
enum Written {
    /// An instant shown in the user's timezone.
    Utc(Instant),
    /// An instant with the offset it was written with; `true` for a leap
    /// second.
    Offset(OffsetDateTime, bool),
    /// A wall-clock time in the user's timezone.
    Local(Local),
    /// A day, placed at local noon.
    Day(Date),
    /// A date the pattern reads but past the years -9999..=9999.
    Beyond,
}

/// Reads `text` as `format`; the error is a message for the preview.
pub(super) fn parse_date(
    text: &str,
    format: &StatementDateFormat,
    tz: &TimeZone,
) -> Result<StatementDate, String> {
    let text = text.trim();
    let written = match format {
        StatementDateFormat::DateTimeUtc => utc(text),
        StatementDateFormat::IsoDate => strptime::parse_day(text, "%Y-%m-%d").map(Written::Day),
        StatementDateFormat::IsoDateTime => iso_date_time(text),
        StatementDateFormat::DayMonthYear => {
            numeric_date(text).and_then(|(day, month, year)| day_of(year, month, day))
        }
        StatementDateFormat::MonthDayYear => {
            numeric_date(text).and_then(|(month, day, year)| day_of(year, month, day))
        }
        StatementDateFormat::Custom { pattern } => custom(text, pattern),
    };
    let not_a_date = || format!("'{text}' is not a date in the chosen format");
    let (at, stamp) = match written {
        Some(Written::Utc(instant)) => (in_zone(instant.timestamp, tz), utc_stamp(instant)),
        Some(Written::Offset(at, leap)) => (
            Some(at),
            utc_stamp(Instant {
                timestamp: at.timestamp(),
                leap,
            }),
        ),
        Some(Written::Local(naive)) => (local(naive.dt, tz), wall_stamp(naive)),
        Some(Written::Day(date)) => (local(date.to_datetime(NOON), tz), date_text(date)),
        Some(Written::Beyond) => return Err(not_a_date()),
        None if text.is_empty() => return Err("the date is empty".to_string()),
        None => return Err(not_a_date()),
    };
    let at = at.ok_or_else(not_a_date)?;
    Ok(StatementDate { at, stamp })
}

/// `2026-09-16 08:54:40 UTC`; the ` UTC` or `Z` suffix may be missing, an
/// explicit offset is honoured.
fn utc(text: &str) -> Option<Written> {
    if let Ok(parsed) = OffsetDateTime::parse_rfc3339_strict(text) {
        return Some(Written::Utc(Instant {
            timestamp: parsed.timestamp(),
            leap: rfc3339_leap(text),
        }));
    }
    let bare = text
        .strip_suffix("UTC")
        .or_else(|| text.strip_suffix("utc"))
        .or_else(|| text.strip_suffix('Z'))
        .unwrap_or(text)
        .trim_end();
    let naive = LOCAL_FORMATS
        .iter()
        .find_map(|format| strptime::parse_local(bare, format))?;
    Some(match Offset::UTC.to_timestamp(naive.dt) {
        Ok(timestamp) => Written::Utc(Instant {
            timestamp,
            leap: naive.leap,
        }),
        Err(_) => Written::Beyond,
    })
}

/// Whether an RFC 3339 text that parsed says `:60`; the seconds sit at a
/// fixed place in it.
fn rfc3339_leap(text: &str) -> bool {
    text.get(17..19) == Some("60")
}

fn iso_date_time(text: &str) -> Option<Written> {
    if let Ok(parsed) = OffsetDateTime::parse_rfc3339_strict(text) {
        return Some(Written::Offset(parsed, rfc3339_leap(text)));
    }
    if let Some(parsed) = OFFSET_FORMATS
        .iter()
        .find_map(|format| strptime::parse_with_offset(text, format))
    {
        return Some(with_offset(parsed));
    }
    LOCAL_FORMATS
        .iter()
        .find_map(|format| strptime::parse_local(text, format))
        .map(Written::Local)
}

/// A chrono pattern, tried with an offset, then as a local date-time, then
/// as a date. A blank pattern reads nothing.
fn custom(text: &str, pattern: &str) -> Option<Written> {
    if let Some(parsed) = strptime::parse_with_offset(text, pattern) {
        return Some(with_offset(parsed));
    }
    if let Some(naive) = strptime::parse_local(text, pattern) {
        return Some(Written::Local(naive));
    }
    strptime::parse_day(text, pattern).map(Written::Day)
}

fn with_offset(parsed: WithOffset) -> Written {
    match OffsetDateTime::from_local(parsed.local.dt, parsed.offset_secs) {
        Some(at) => Written::Offset(at, parsed.local.leap),
        None => Written::Beyond,
    }
}

/// Three numbers split by the same `/`, `.` or `-`, in file order. A year
/// below 100 is in this century, also when written with four digits (`0024`),
/// which quick-add reads as the year 24.
fn numeric_date(text: &str) -> Option<(u32, u32, i32)> {
    let separator = text.chars().find(|c| !c.is_ascii_digit())?;
    if !matches!(separator, '/' | '.' | '-') {
        return None;
    }
    let parts = split_numeric(text, separator)?;
    let &[first, second, year] = parts.as_slice() else {
        return None;
    };
    if first.len() > 2 || second.len() > 2 || !matches!(year.len(), 2 | 4) {
        return None;
    }
    let year: i32 = year.parse().ok()?;
    let year = if year < 100 { 2000 + year } else { year };
    Some((first.parse().ok()?, second.parse().ok()?, year))
}

fn day_of(year: i32, month: u32, day: u32) -> Option<Written> {
    ymd(year.into(), month.into(), day.into()).map(Written::Day)
}

/// `timestamp` at the offset `tz` has then.
fn in_zone(timestamp: Timestamp, tz: &TimeZone) -> Option<OffsetDateTime> {
    OffsetDateTime::from_timestamp(timestamp, tz.to_offset(timestamp).seconds())
}

/// Where a wall-clock time falls in a timezone.
enum Placed {
    At(OffsetDateTime),
    /// The clock skipped it.
    Gap,
    /// The instant is past jiff's range.
    Beyond,
}

/// The first instant `naive` names in `tz`.
fn earliest(naive: DateTime, tz: &TimeZone) -> Placed {
    let at = |offset: Offset| {
        OffsetDateTime::from_local(naive, offset.seconds()).map_or(Placed::Beyond, Placed::At)
    };
    match tz.to_ambiguous_timestamp(naive).offset() {
        AmbiguousOffset::Unambiguous { offset } => at(offset),
        AmbiguousOffset::Gap { .. } => Placed::Gap,
        // Before the change the clock was ahead: its reading comes first.
        AmbiguousOffset::Fold { before, .. } => at(before),
    }
}

/// A wall-clock time in `tz`. The repeated hour of a DST change resolves to
/// its first occurrence; the skipped hour moves forward by an hour, which is
/// what the clock showed (also when the gap is shorter, as on Lord Howe);
/// failing that, the time is read as UTC.
fn local(naive: DateTime, tz: &TimeZone) -> Option<OffsetDateTime> {
    match earliest(naive, tz) {
        Placed::At(at) => return Some(at),
        Placed::Beyond => return None,
        Placed::Gap => {}
    }
    let later = naive.checked_add(1.hour()).ok()?;
    match earliest(later, tz) {
        Placed::At(at) => Some(at),
        Placed::Beyond => None,
        Placed::Gap => in_zone(Offset::UTC.to_timestamp(naive).ok()?, tz),
    }
}

/// The wall clock as the file wrote it, a leap second as `:60`.
fn wall_stamp(naive: Local) -> String {
    let dt = naive.dt;
    let second = if naive.leap { 60 } else { dt.second() };
    format!(
        "{}T{:02}:{:02}:{second:02}",
        date_text(dt.date()),
        dt.hour(),
        dt.minute()
    )
}

/// The instant in UTC, whole seconds: `2026-09-16T08:54:40Z`.
fn utc_stamp(instant: Instant) -> String {
    let dt = Offset::UTC.to_datetime(instant.timestamp);
    let mut stamp = wall_stamp(Local {
        dt,
        leap: instant.leap,
    });
    stamp.push('Z');
    stamp
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    fn rome() -> TimeZone {
        time_zone("Europe/Rome").unwrap()
    }

    fn parse(text: &str, format: &StatementDateFormat) -> String {
        parse_date(text, format, &rome()).unwrap().at.to_rfc3339()
    }

    fn stamp(text: &str, format: &StatementDateFormat, tz: &TimeZone) -> String {
        parse_date(text, format, tz).unwrap().stamp
    }

    #[test]
    fn time_zones_are_spelled_as_the_database_spells_them() {
        assert!(time_zone("Europe/Rome").is_some());
        assert!(time_zone("UTC").is_some());
        assert!(time_zone("US/Eastern").is_some());
        for name in [
            "europe/rome",
            "EUROPE/ROME",
            "Europe/Atlantis",
            "",
            "+02:00",
        ] {
            assert!(time_zone(name).is_none(), "{name:?}");
        }
    }

    #[test]
    fn the_stamp_is_what_the_file_says_whatever_the_timezone() {
        let new_york = time_zone("America/New_York").unwrap();
        for tz in [rome(), new_york.clone()] {
            assert_eq!(
                stamp(
                    "2026-09-16 08:54:40 UTC",
                    &StatementDateFormat::DateTimeUtc,
                    &tz
                ),
                "2026-09-16T08:54:40Z"
            );
            assert_eq!(
                stamp(
                    "2026-09-16T10:54:40.5+02:00",
                    &StatementDateFormat::IsoDateTime,
                    &tz
                ),
                "2026-09-16T08:54:40Z"
            );
            assert_eq!(
                stamp(
                    "2026-09-16T10:54:40",
                    &StatementDateFormat::IsoDateTime,
                    &tz
                ),
                "2026-09-16T10:54:40"
            );
            assert_eq!(
                stamp("16/09/2026", &StatementDateFormat::DayMonthYear, &tz),
                "2026-09-16"
            );
        }
        let rome = parse_date("16/09/2026", &StatementDateFormat::DayMonthYear, &rome()).unwrap();
        let ny = parse_date("16/09/2026", &StatementDateFormat::DayMonthYear, &new_york).unwrap();
        assert_ne!(rome.at, ny.at);
    }

    #[test]
    fn a_numeric_year_below_100_is_in_this_century() {
        let format = StatementDateFormat::DayMonthYear;
        for text in ["16/9/26", "16.09.0026", "16-09-2026"] {
            assert_eq!(stamp(text, &format, &rome()), "2026-09-16", "{text:?}");
        }
        for text in [
            "016/09/2026",
            "16/09/026",
            "16//2026",
            "16/09/2026/",
            "16/09.2026",
        ] {
            assert!(parse_date(text, &format, &rome()).is_err(), "{text:?}");
        }
    }

    #[test]
    fn a_leap_second_stays_in_the_stamp() {
        let utc = TimeZone::UTC;
        let read = |text: &str, format: &StatementDateFormat| {
            let date = parse_date(text, format, &utc).unwrap();
            (date.at.to_rfc3339(), date.stamp)
        };
        assert_eq!(
            read("2016-12-31T23:59:60.5Z", &StatementDateFormat::DateTimeUtc),
            (
                "2016-12-31T23:59:59.500+00:00".to_string(),
                "2016-12-31T23:59:60Z".to_string()
            )
        );
        assert_eq!(
            read("2016-12-31 23:59:60", &StatementDateFormat::IsoDateTime),
            (
                "2016-12-31T23:59:59+00:00".to_string(),
                "2016-12-31T23:59:60".to_string()
            )
        );
    }

    #[test]
    fn utc_instants_are_shown_in_the_timezone() {
        let format = StatementDateFormat::DateTimeUtc;
        assert_eq!(
            parse("2026-09-16 08:54:40 UTC", &format),
            "2026-09-16T10:54:40+02:00"
        );
        assert_eq!(
            parse("2026-03-31 23:30:00 UTC", &format),
            "2026-04-01T01:30:00+02:00"
        );
        assert_eq!(
            parse("2026-01-10 23:30:00", &format),
            "2026-01-11T00:30:00+01:00"
        );
        assert_eq!(
            parse("2026-01-10T23:30:00.250Z", &format),
            "2026-01-11T00:30:00.250+01:00"
        );
        assert!(parse_date("16/09/2026", &format, &rome()).is_err());
    }

    #[test]
    fn iso_date_times_keep_a_written_offset() {
        let format = StatementDateFormat::IsoDateTime;
        assert_eq!(
            parse("2026-09-16T08:54:40-04:00", &format),
            "2026-09-16T08:54:40-04:00"
        );
        assert_eq!(
            parse("2026-09-16 08:54:40+0530", &format),
            "2026-09-16T08:54:40+05:30"
        );
        assert_eq!(
            parse("2026-09-16T08:54:40", &format),
            "2026-09-16T08:54:40+02:00"
        );
        assert_eq!(
            parse("2026-12-16 08:54", &format),
            "2026-12-16T08:54:00+01:00"
        );
    }

    #[test]
    fn dates_without_a_time_sit_at_local_noon() {
        let noon_rome = "2026-09-16T12:00:00+02:00";
        assert_eq!(
            parse("2026-09-16", &StatementDateFormat::IsoDate),
            noon_rome
        );
        for text in ["16/09/2026", "16.09.2026", "16-09-2026", "16/9/26"] {
            assert_eq!(parse(text, &StatementDateFormat::DayMonthYear), noon_rome);
        }
        assert_eq!(
            parse("09/16/2026", &StatementDateFormat::MonthDayYear),
            noon_rome
        );
        assert_eq!(
            parse("01/02/2026", &StatementDateFormat::DayMonthYear),
            "2026-02-01T12:00:00+01:00"
        );
    }

    #[test]
    fn impossible_or_malformed_dates_are_refused() {
        for text in [
            "31/02/2026",
            "16/09",
            "16/09/2026/1",
            "16 09 2026",
            "16/09-2026",
            "",
            "1/2/203",
        ] {
            assert!(
                parse_date(text, &StatementDateFormat::DayMonthYear, &rome()).is_err(),
                "{text:?}"
            );
        }
        assert!(parse_date("16/09/2026", &StatementDateFormat::MonthDayYear, &rome()).is_err());
        assert!(parse_date("2026-09-16T08:00", &StatementDateFormat::IsoDate, &rome()).is_err());
    }

    #[test]
    fn custom_patterns_read_as_chrono_read_them() {
        let pattern = |p: &str| StatementDateFormat::Custom {
            pattern: p.to_string(),
        };
        assert_eq!(
            parse("16 Sep 2026 07:05", &pattern("%d %b %Y %H:%M")),
            "2026-09-16T07:05:00+02:00"
        );
        assert_eq!(
            parse("20260916", &pattern("%Y%m%d")),
            "2026-09-16T12:00:00+02:00"
        );
        assert_eq!(
            parse("16.09.2026 07:05 +0000", &pattern("%d.%m.%Y %H:%M %z")),
            "2026-09-16T07:05:00+00:00"
        );
        for blank in ["", "  "] {
            assert!(parse_date("2026-09-16", &pattern(blank), &rome()).is_err());
            assert!(parse_date("", &pattern(blank), &rome()).is_err());
        }
    }

    #[test]
    fn more_custom_patterns_read_as_chrono_read_them() {
        let read = |p: &str, text: &str| {
            let format = StatementDateFormat::Custom {
                pattern: p.to_string(),
            };
            parse_date(text, &format, &TimeZone::UTC)
                .map(|date| (date.at.to_rfc3339(), date.stamp))
                .ok()
        };
        let at = |at: &str, stamp: &str| Some((at.to_string(), stamp.to_string()));
        // Padding flags, composite specifiers and whitespace anywhere.
        assert_eq!(
            read("%-d/%-m/%Y", "6/9/2026"),
            at("2026-09-06T12:00:00+00:00", "2026-09-06")
        );
        assert_eq!(
            read("%F %T", "2026-09-16  7:05:09"),
            at("2026-09-16T07:05:09+00:00", "2026-09-16T07:05:09")
        );
        assert_eq!(
            read("%D", "09/16/26"),
            at("2026-09-16T12:00:00+00:00", "2026-09-16")
        );
        assert_eq!(
            read("%v", " 6-Sep-2026"),
            at("2026-09-06T12:00:00+00:00", "2026-09-06")
        );
        assert_eq!(
            read("%c", "Wed Sep 16 07:05:09 2026"),
            at("2026-09-16T07:05:09+00:00", "2026-09-16T07:05:09")
        );
        assert_eq!(
            read("%r %d/%m/%Y", "07:05:09 PM 16/09/2026"),
            at("2026-09-16T19:05:09+00:00", "2026-09-16T19:05:09")
        );
        assert_eq!(
            read("%+", "2026-09-16T07:05:09.5+02:00"),
            at("2026-09-16T07:05:09.500+02:00", "2026-09-16T05:05:09Z")
        );
        assert_eq!(
            read("%+", "2026-09-16 07:05:09 UTC"),
            at("2026-09-16T07:05:09+00:00", "2026-09-16T07:05:09Z")
        );
        assert_eq!(
            read("%Y-%m-%d %H:%M %Z", "2026-09-16 07:05 CEST"),
            at("2026-09-16T07:05:00+00:00", "2026-09-16T07:05:00")
        );
        assert_eq!(
            read("%Y-%m-%d %H:%M:%S%3f", "2026-09-16 07:05:09250"),
            at("2026-09-16T07:05:09.250+00:00", "2026-09-16T07:05:09")
        );
        assert_eq!(
            read("%Y-%m-%d %H:%M:%S.%f", "2026-09-16 07:05:09.000250000"),
            at("2026-09-16T07:05:09.000250+00:00", "2026-09-16T07:05:09")
        );
        assert_eq!(
            read("%Y-%m-%d %H:%M %::z", "2026-09-16 07:05 -04 30"),
            at("2026-09-16T07:05:00-04:30", "2026-09-16T11:35:00Z")
        );
        assert_eq!(
            read("%Y-%m-%d %H:%M %#z", "2026-09-16 07:05 Z"),
            at("2026-09-16T07:05:00+00:00", "2026-09-16T07:05:00Z")
        );
        // An offset of a day or more is no offset: the wall clock stays.
        assert_eq!(
            read("%Y-%m-%d %H:%M %z", "2026-09-16 07:05 +2400"),
            at("2026-09-16T07:05:00+00:00", "2026-09-16T07:05:00")
        );
        // Week dates, day of the year, quarter, century and weekday numbers.
        assert_eq!(
            read("%G-W%V-%u", "2026-W38-3"),
            at("2026-09-16T12:00:00+00:00", "2026-09-16")
        );
        assert_eq!(
            read("%Y %U %w", "2026 37 3"),
            at("2026-09-16T12:00:00+00:00", "2026-09-16")
        );
        assert_eq!(
            read("%Y %W %a", "2026 37 Wed"),
            at("2026-09-16T12:00:00+00:00", "2026-09-16")
        );
        assert_eq!(
            read("%Y %W %a", "2026 37 Thu"),
            at("2026-09-17T12:00:00+00:00", "2026-09-17")
        );
        assert_eq!(
            read("%C%y-%m-%d", "1999-12-31"),
            at("1999-12-31T12:00:00+00:00", "1999-12-31")
        );
        assert_eq!(
            read("%q %Y-%m-%d", "3 2026-09-16"),
            at("2026-09-16T12:00:00+00:00", "2026-09-16")
        );
        assert_eq!(read("%q %Y-%m-%d", "2 2026-09-16"), None);
        assert_eq!(read("%Y-%j", "2026-366"), None);
        assert_eq!(
            read("%Y-%j", "2024-366"),
            at("2024-12-31T12:00:00+00:00", "2024-12-31")
        );
        // A timestamp with fields must agree with them.
        assert_eq!(
            read("%s %Y", "1789563880 2026"),
            at("2026-09-16T13:04:40+00:00", "2026-09-16T13:04:40Z")
        );
        assert_eq!(read("%s %Y", "1789563880 2025"), None);
        // Patterns chrono refused.
        for refused in ["%-D", "%#d", "%:y", "%.4f", "%4f", "%E", "%", "%-"] {
            assert_eq!(read(refused, "2026"), None, "{refused}");
        }
        // Signed and wider years.
        assert_eq!(
            read("%Y-%m-%d", "+2026-09-16"),
            at("2026-09-16T12:00:00+00:00", "2026-09-16")
        );
        assert_eq!(
            read("%Y-%m-%d", "-0001-01-01"),
            at("-0001-01-01T12:00:00+00:00", "-0001-01-01")
        );
        assert_eq!(read("%Y-%m-%d", "+10000-01-01"), None);
    }

    #[test]
    fn the_skipped_hour_moves_forward_and_the_repeated_one_takes_the_first() {
        let format = StatementDateFormat::IsoDateTime;
        assert_eq!(
            parse("2026-03-29T02:30:00", &format),
            "2026-03-29T03:30:00+02:00"
        );
        assert_eq!(
            parse("2026-10-25T02:30:00", &format),
            "2026-10-25T02:30:00+02:00"
        );
    }

    #[test]
    fn instants_past_the_calendar_are_refused() {
        let new_york = time_zone("America/New_York").unwrap();
        // jiff's last instant is 9999-12-30T22:00Z; read as UTC this wall
        // clock would still fit, but it names a later instant.
        assert!(
            parse_date(
                "9999-12-30T21:00:00",
                &StatementDateFormat::IsoDateTime,
                &new_york
            )
            .is_err()
        );
        assert!(
            parse_date(
                "9999-12-31T01:00:00+01:00",
                &StatementDateFormat::IsoDateTime,
                &rome()
            )
            .is_err()
        );
    }
}
