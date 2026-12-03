//! Dates and times on jiff that read and write exactly what chrono did.
//!
//! [`OffsetDateTime`] stands in for chrono's `DateTime<FixedOffset>`: an
//! instant plus the offset it was recorded with. Logs already hold chrono's
//! JSON, so its text forms copy chrono's byte for byte:
//!
//! - serde: `2024-03-01T10:00:00.250+01:00`, a zero offset written `Z`, the
//!   fraction in 0, 3, 6 or 9 digits, the offset rounded to whole minutes;
//! - [`OffsetDateTime::to_rfc3339_secs`]: the same without the fraction (cut,
//!   not rounded) and `+00:00` unless `Z` is asked for;
//! - [`Display`](fmt::Display): `2024-03-01 10:00:00.250 +01:00`, the offset
//!   with its seconds when it has any;
//! - parsing: chrono's relaxed RFC 3339 (`T`, `t` or a space between date and
//!   time, `Z`, `UTC`, `+HH:MM`, `+HHMM`, spaces around the parts), with the
//!   same error messages.
//!
//! Equality, ordering and hashing look at the instant only, as chrono's do:
//! the same moment written with two offsets is equal.
//!
//! What chrono can hold and this type cannot: years outside -9999..=9999 and
//! leap seconds. A parsed `:60` becomes `:59` with the same fraction.
#![cfg_attr(not(test), expect(dead_code, reason = "not wired in yet"))]

use std::cmp::Ordering;
use std::fmt::{self, Write as _};
use std::hash::{Hash, Hasher};
use std::str::FromStr;

use jiff::Timestamp;
use jiff::civil::{Date, DateTime, Time};
use jiff::tz::Offset;
use serde::{Deserialize, Deserializer, Serialize, Serializer, de};

const NANOS_PER_SECOND: i128 = 1_000_000_000;
/// chrono's `FixedOffset` takes offsets strictly inside one day.
const MAX_OFFSET_SECONDS: i32 = 86_399;

/// An instant and the UTC offset it was written with.
#[derive(Clone, Copy)]
pub struct OffsetDateTime {
    timestamp: Timestamp,
    offset: Offset,
}

impl OffsetDateTime {
    /// `secs` since the Unix epoch, shown at `offset_secs` east of UTC; `None`
    /// when either is out of range (offsets must be within ±86 399 seconds).
    pub fn from_unix(secs: i64, offset_secs: i32) -> Option<Self> {
        Self::from_timestamp(from_unix(secs)?, offset_secs)
    }

    /// Like [`Self::from_unix`] for an instant with a fraction.
    pub fn from_timestamp(timestamp: Timestamp, offset_secs: i32) -> Option<Self> {
        if offset_secs.unsigned_abs() > MAX_OFFSET_SECONDS.unsigned_abs() {
            return None;
        }
        let offset = Offset::from_seconds(offset_secs).ok()?;
        Some(Self { timestamp, offset })
    }

    pub fn timestamp(self) -> Timestamp {
        self.timestamp
    }

    /// Whole seconds since the Unix epoch, rounded down like chrono's
    /// `timestamp()`.
    pub fn unix_seconds(self) -> i64 {
        unix_seconds(self.timestamp)
    }

    pub fn offset_seconds(self) -> i32 {
        self.offset.seconds()
    }

    /// The wall-clock date and time at the offset.
    pub fn local(self) -> DateTime {
        self.offset.to_datetime(self.timestamp)
    }

    pub fn local_date(self) -> Date {
        self.local().date()
    }

    pub fn local_time(self) -> Time {
        self.local().time()
    }

    /// chrono's relaxed RFC 3339, the parser behind its `FromStr` and serde.
    pub fn parse_rfc3339(s: &str) -> Result<Self, ParseError> {
        parse_relaxed(s)
    }

    /// Whole seconds, the fraction cut off: chrono's
    /// `to_rfc3339_opts(SecondsFormat::Secs, use_z)`.
    pub fn to_rfc3339_secs(self, use_z: bool) -> String {
        let mut out = String::with_capacity(25);
        let local = self.local();
        write_date(&mut out, local.date());
        out.push('T');
        write_hms(&mut out, local.time());
        write_rfc3339_offset(&mut out, self.offset_seconds(), use_z);
        out
    }

    /// The serde form: chrono's `to_rfc3339_opts(SecondsFormat::AutoSi, true)`.
    fn write_rfc3339(self, w: &mut impl fmt::Write) {
        let local = self.local();
        write_date(w, local.date());
        let _ = w.write_char('T');
        write_time(w, local.time());
        write_rfc3339_offset(w, self.offset_seconds(), true);
    }
}

/// Whole seconds since the Unix epoch, rounded down (jiff's `as_second`
/// rounds toward zero, which differs before 1970).
pub fn unix_seconds(timestamp: Timestamp) -> i64 {
    // jiff's whole range is a few hundred billion seconds: the cast is exact.
    timestamp.as_nanosecond().div_euclid(NANOS_PER_SECOND) as i64
}

/// The instant `secs` after the Unix epoch, `None` outside jiff's range.
pub fn from_unix(secs: i64) -> Option<Timestamp> {
    Timestamp::from_second(secs).ok()
}

impl PartialEq for OffsetDateTime {
    fn eq(&self, other: &Self) -> bool {
        self.timestamp == other.timestamp
    }
}

impl Eq for OffsetDateTime {}

impl PartialOrd for OffsetDateTime {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for OffsetDateTime {
    fn cmp(&self, other: &Self) -> Ordering {
        self.timestamp.cmp(&other.timestamp)
    }
}

impl Hash for OffsetDateTime {
    fn hash<H: Hasher>(&self, state: &mut H) {
        self.timestamp.hash(state);
    }
}

/// chrono's `Display`: `2024-03-01 10:00:00.250 +01:00`.
impl fmt::Display for OffsetDateTime {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let local = self.local();
        write_date(f, local.date());
        f.write_char(' ')?;
        write_time(f, local.time());
        f.write_char(' ')?;
        write_plain_offset(f, self.offset_seconds());
        Ok(())
    }
}

/// chrono's `Debug`: `2024-03-01T10:00:00.250+01:00`.
impl fmt::Debug for OffsetDateTime {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let local = self.local();
        write_date(f, local.date());
        f.write_char('T')?;
        write_time(f, local.time());
        write_plain_offset(f, self.offset_seconds());
        Ok(())
    }
}

impl FromStr for OffsetDateTime {
    type Err = ParseError;

    fn from_str(s: &str) -> Result<Self, ParseError> {
        parse_relaxed(s)
    }
}

impl Serialize for OffsetDateTime {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        struct Rfc3339(OffsetDateTime);
        impl fmt::Display for Rfc3339 {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                self.0.write_rfc3339(f);
                Ok(())
            }
        }
        serializer.collect_str(&Rfc3339(*self))
    }
}

impl<'de> Deserialize<'de> for OffsetDateTime {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct Visitor;
        impl de::Visitor<'_> for Visitor {
            type Value = OffsetDateTime;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("an RFC 3339 formatted date and time string")
            }

            fn visit_str<E: de::Error>(self, value: &str) -> Result<OffsetDateTime, E> {
                value.parse().map_err(E::custom)
            }
        }
        deserializer.deserialize_str(Visitor)
    }
}

// ---- writing ---------------------------------------------------------------
//
// Writes into a `String` or a `Formatter` cannot fail on our side, so their
// results are dropped.

fn write_two(w: &mut impl fmt::Write, n: i32) {
    let _ = write!(w, "{n:02}");
}

/// Four digits for years 0..=9999, otherwise a sign and at least four.
fn write_date(w: &mut impl fmt::Write, date: Date) {
    let year = i32::from(date.year());
    if (0..=9999).contains(&year) {
        let _ = write!(w, "{year:04}");
    } else {
        let _ = write!(w, "{year:+05}");
    }
    let _ = w.write_char('-');
    write_two(w, i32::from(date.month()));
    let _ = w.write_char('-');
    write_two(w, i32::from(date.day()));
}

fn write_hms(w: &mut impl fmt::Write, time: Time) {
    write_two(w, i32::from(time.hour()));
    let _ = w.write_char(':');
    write_two(w, i32::from(time.minute()));
    let _ = w.write_char(':');
    write_two(w, i32::from(time.second()));
}

/// `HH:MM:SS` and the fraction in the fewest of 3, 6 or 9 digits.
fn write_time(w: &mut impl fmt::Write, time: Time) {
    write_hms(w, time);
    let nano = time.subsec_nanosecond();
    let _ = if nano == 0 {
        Ok(())
    } else if nano % 1_000_000 == 0 {
        write!(w, ".{:03}", nano / 1_000_000)
    } else if nano % 1_000 == 0 {
        write!(w, ".{:06}", nano / 1_000)
    } else {
        write!(w, ".{nano:09}")
    };
}

/// `Z` (when allowed and the offset is exactly zero) or `+HH:MM`, the seconds
/// rounded to the nearest minute.
fn write_rfc3339_offset(w: &mut impl fmt::Write, secs: i32, use_z: bool) {
    if use_z && secs == 0 {
        let _ = w.write_char('Z');
        return;
    }
    let sign = if secs < 0 { '-' } else { '+' };
    let minutes = (secs.abs() + 30) / 60;
    let _ = w.write_char(sign);
    write_two(w, minutes / 60);
    let _ = w.write_char(':');
    write_two(w, minutes % 60);
}

/// `+HH:MM`, or `+HH:MM:SS` when the offset has seconds.
fn write_plain_offset(w: &mut impl fmt::Write, secs: i32) {
    let sign = if secs < 0 { '-' } else { '+' };
    let abs = secs.abs();
    let _ = w.write_char(sign);
    write_two(w, abs / 3600);
    let _ = w.write_char(':');
    write_two(w, abs / 60 % 60);
    if abs % 60 != 0 {
        let _ = w.write_char(':');
        write_two(w, abs % 60);
    }
}

// ---- parsing ---------------------------------------------------------------

/// Why a string is not a date and time; the messages are chrono's.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ParseError {
    OutOfRange,
    Invalid,
    TooShort,
    TooLong,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::OutOfRange => "input is out of range",
            Self::Invalid => "input contains invalid characters",
            Self::TooShort => "premature end of input",
            Self::TooLong => "trailing input",
        })
    }
}

impl std::error::Error for ParseError {}

type Scan<'a, T> = Result<(&'a str, T), ParseError>;

/// chrono's `scan::number`: `min` to `max` ASCII digits, more are left over.
fn number(s: &str, min: usize, max: usize) -> Scan<'_, i64> {
    let bytes = s.as_bytes();
    if bytes.len() < min {
        return Err(ParseError::TooShort);
    }
    let mut n = 0i64;
    for (i, &c) in bytes.iter().take(max).enumerate() {
        if !c.is_ascii_digit() {
            return if i < min {
                Err(ParseError::Invalid)
            } else {
                Ok((&s[i..], n))
            };
        }
        n = n
            .checked_mul(10)
            .and_then(|n| n.checked_add(i64::from(c - b'0')))
            .ok_or(ParseError::OutOfRange)?;
    }
    Ok((&s[max.min(bytes.len())..], n))
}

/// A field of at most `width` digits after optional whitespace, checked
/// against `range` as soon as it is read (chrono's `Parsed::set_*`).
fn field(s: &str, width: usize, range: std::ops::RangeInclusive<i64>) -> Scan<'_, i64> {
    let (s, v) = number(s.trim_start(), 1, width)?;
    if !range.contains(&v) {
        return Err(ParseError::OutOfRange);
    }
    Ok((s, v))
}

/// Optional whitespace, then `c`.
fn literal(s: &str, c: char) -> Result<&str, ParseError> {
    let s = s.trim_start();
    match s.strip_prefix(c) {
        Some(rest) => Ok(rest),
        None if s.is_empty() => Err(ParseError::TooShort),
        None => Err(ParseError::Invalid),
    }
}

/// A year with an optional sign; without one, at most four digits.
fn year(s: &str) -> Scan<'_, i64> {
    let s = s.trim_start();
    let (s, v) = if let Some(rest) = s.strip_prefix('-') {
        let (s, v) = number(rest, 1, usize::MAX)?;
        (s, -v)
    } else if let Some(rest) = s.strip_prefix('+') {
        number(rest, 1, usize::MAX)?
    } else {
        number(s, 1, 4)?
    };
    if i32::try_from(v).is_err() {
        return Err(ParseError::OutOfRange);
    }
    Ok((s, v))
}

/// `.` and one to nine digits, further digits skipped; nothing if no dot.
fn fraction(s: &str) -> Scan<'_, i64> {
    let Some(digits) = s.strip_prefix('.') else {
        return Ok((s, 0));
    };
    let (rest, v) = number(digits, 1, 9)?;
    let consumed = digits.len() - rest.len();
    let scale = 10i64.pow(u32::try_from(9 - consumed).unwrap_or(0));
    let rest = rest.trim_start_matches(|c: char| c.is_ascii_digit());
    Ok((rest, v * scale))
}

/// chrono's `scan::timezone_offset` with colons or spaces between hours and
/// minutes, `Z`, and U+2212 MINUS SIGN allowed; minutes are required.
fn offset(mut s: &str) -> Scan<'_, i64> {
    if let Some(b'Z' | b'z') = s.as_bytes().first() {
        return Ok((&s[1..], 0));
    }
    let negative = match s.chars().next() {
        Some('+') => false,
        Some('-' | '\u{2212}') => true,
        Some(_) => return Err(ParseError::Invalid),
        None => return Err(ParseError::TooShort),
    };
    s = &s[s.chars().next().map_or(0, char::len_utf8)..];
    let hours = match s.as_bytes() {
        [h1 @ b'0'..=b'9', h2 @ b'0'..=b'9', ..] => i64::from((h1 - b'0') * 10 + (h2 - b'0')),
        [_, _, ..] => return Err(ParseError::Invalid),
        _ => return Err(ParseError::TooShort),
    };
    s = s[2..].trim_start_matches(|c: char| c == ':' || c.is_whitespace());
    let minutes = match s.as_bytes() {
        [m1 @ b'0'..=b'5', m2 @ b'0'..=b'9', ..] => i64::from((m1 - b'0') * 10 + (m2 - b'0')),
        [b'6'..=b'9', b'0'..=b'9', ..] => return Err(ParseError::OutOfRange),
        [_, _, ..] => return Err(ParseError::Invalid),
        _ => return Err(ParseError::TooShort),
    };
    let secs = hours * 3600 + minutes * 60;
    Ok((&s[2..], if negative { -secs } else { secs }))
}

/// A port of chrono's `parse_rfc3339_relaxed` plus the checks of its
/// `FromStr` and `Parsed::to_datetime`, in the same order so that the same
/// input fails with the same error.
fn parse_relaxed(s: &str) -> Result<OffsetDateTime, ParseError> {
    let (s, year) = year(s)?;
    let s = literal(s, '-')?;
    let (s, month) = field(s, 2, 1..=12)?;
    let s = literal(s, '-')?;
    let (s, day) = field(s, 2, 1..=31)?;

    let s = match s.as_bytes().first() {
        Some(b't' | b'T' | b' ') => &s[1..],
        Some(_) => return Err(ParseError::Invalid),
        None => return Err(ParseError::TooShort),
    };

    let (s, hour) = field(s, 2, 0..=23)?;
    let s = literal(s, ':')?;
    let (s, minute) = field(s, 2, 0..=59)?;
    let s = literal(s, ':')?;
    let (s, second) = field(s, 2, 0..=60)?;
    let (s, nano) = fraction(s)?;
    let s = s.trim_start();
    let (s, offset_secs) = match s.as_bytes() {
        [a, b, c, ..] if [*a, *b, *c].eq_ignore_ascii_case(b"UTC") => (&s[3..], 0),
        _ => offset(s)?,
    };
    if !s.trim_start().is_empty() {
        return Err(ParseError::TooLong);
    }

    // Every field was range-checked above, so these conversions hold; a
    // failure means a year or instant beyond jiff's range.
    let narrow = |v: i64| i8::try_from(v).map_err(|_| ParseError::OutOfRange);
    let year = i16::try_from(year).map_err(|_| ParseError::OutOfRange)?;
    let date = Date::new(year, narrow(month)?, narrow(day)?).map_err(|_| ParseError::OutOfRange)?;
    // A leap second becomes the second before it.
    let second = second.min(59);
    let nano = i32::try_from(nano).map_err(|_| ParseError::OutOfRange)?;
    let time = Time::new(narrow(hour)?, narrow(minute)?, narrow(second)?, nano)
        .map_err(|_| ParseError::OutOfRange)?;
    let offset_secs = i32::try_from(offset_secs).map_err(|_| ParseError::OutOfRange)?;
    if offset_secs.abs() > MAX_OFFSET_SECONDS {
        return Err(ParseError::OutOfRange);
    }
    let offset = Offset::from_seconds(offset_secs).map_err(|_| ParseError::OutOfRange)?;
    let timestamp = offset
        .to_timestamp(DateTime::from_parts(date, time))
        .map_err(|_| ParseError::OutOfRange)?;
    Ok(OffsetDateTime { timestamp, offset })
}

#[cfg(test)]
mod tests;
