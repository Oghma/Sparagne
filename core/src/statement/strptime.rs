//! chrono's `strftime` parsing on jiff's calendar: the patterns users keep in
//! their import mappings, and the built-in formats, read exactly as chrono's
//! `DateTime::<FixedOffset>::parse_from_str`, `NaiveDateTime::parse_from_str`
//! and `NaiveDate::parse_from_str` read them.
//!
//! jiff's own `strtime` is not a drop-in: `%b` also takes full month names
//! and `%B` refuses short ones, `%y` puts `69` in 1969, `%.3f` takes `.5`,
//! `%z` refuses `-04:00` and `%:z` refuses `+0200`, there is no `%#z`, `%Q`
//! is a time zone name, and `%Y-%m-%d %H` reads a time where chrono finds
//! none. So the scanner, the field checks and the resolution below follow
//! chrono 0.4.45 (`format/{strftime,parse,scan,parsed}.rs`) step by step,
//! with jiff's dates and times underneath.
//!
//! What jiff cannot hold: years outside -9999..=9999, where chrono reached
//! ±262 143. A date out there is refused; the caller refuses an instant past
//! jiff's range too, so the result is the same as before, when such a date
//! failed on its way into jiff. A leap second (`:60`) is kept as `:59` with
//! [`Local::leap`] set, as chrono keeps it as `:59` plus a second of fraction.

use jiff::ToSpan as _;
use jiff::civil::{Date, DateTime, ISOWeekDate, Time, Weekday};

use crate::when::{add_days, days_between, ymd};

/// A wall-clock date and time.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Local {
    /// A leap second is `:59`, with the same fraction.
    pub dt: DateTime,
    /// The text said `:60`.
    pub leap: bool,
}

/// A wall-clock date and time and the offset written with it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct WithOffset {
    pub local: Local,
    /// Seconds east of UTC, within ±86 399.
    pub offset_secs: i32,
}

/// chrono's `DateTime::<FixedOffset>::parse_from_str`: the pattern must give
/// an offset, or a Unix timestamp (`%s`), read at UTC.
pub(super) fn parse_with_offset(text: &str, pattern: &str) -> Option<WithOffset> {
    parse(text, pattern)?.to_datetime().ok()
}

/// chrono's `NaiveDateTime::parse_from_str`: a written offset is checked but
/// not applied.
pub(super) fn parse_local(text: &str, pattern: &str) -> Option<Local> {
    parse(text, pattern)?.to_naive_datetime_with_offset(0).ok()
}

/// chrono's `NaiveDate::parse_from_str`: time fields are read and ignored.
pub(super) fn parse_day(text: &str, pattern: &str) -> Option<Date> {
    parse(text, pattern)?.to_naive_date().ok()
}

/// The fields of `text`, read whole with `pattern`; `None` when the pattern
/// has a specifier chrono does not know or the text does not fit it.
fn parse(text: &str, pattern: &str) -> Option<Parsed> {
    let items = items(pattern)?;
    let mut parsed = Parsed::default();
    let rest = parse_items(&mut parsed, text, &items).ok()?;
    rest.is_empty().then_some(parsed)
}

// ---- the pattern -----------------------------------------------------------

#[derive(Clone, Copy, Debug)]
enum Numeric {
    Year,
    YearDiv100,
    YearMod100,
    IsoYear,
    IsoYearMod100,
    Quarter,
    Month,
    Day,
    WeekFromSun,
    WeekFromMon,
    IsoWeek,
    NumDaysFromSun,
    WeekdayFromMon,
    Ordinal,
    Hour,
    Hour12,
    Minute,
    Second,
    Nanosecond,
    Timestamp,
}

#[derive(Clone, Copy, Debug)]
enum Fixed {
    ShortMonthName,
    LongMonthName,
    ShortWeekdayName,
    LongWeekdayName,
    AmPm,
    /// `%.f`: a dot and one to nine digits, or nothing.
    Fraction,
    /// `%.3f`, `%.6f`, `%.9f`: a dot and exactly that many digits, or nothing.
    FractionDigits(usize),
    /// `%3f`, `%6f`, `%9f`: exactly that many digits.
    FractionNoDot(usize),
    /// `%Z`: skipped up to the next whitespace.
    TimezoneName,
    /// `%z`, `%:z`, `%::z`, `%:::z`: all read `+HH:MM` and `+HHMM` alike.
    TimezoneOffset,
    /// `%#z`: also `Z` and `+HH`.
    TimezoneOffsetPermissive,
    /// `%+`: chrono's relaxed RFC 3339.
    Rfc3339,
}

#[derive(Clone, Copy, Debug)]
enum Item<'a> {
    Literal(&'a str),
    /// Whitespace in the pattern: any whitespace, or none, in the text.
    Space,
    Numeric(Numeric),
    Fixed(Fixed),
}

/// chrono's `StrftimeItems`; `None` for a pattern with a specifier it marks
/// as an error, since parsing would reach it and fail.
fn items(pattern: &str) -> Option<Vec<Item<'_>>> {
    let mut out = Vec::new();
    let mut rest = pattern;
    while let Some(c) = rest.chars().next() {
        if c == '%' {
            rest = specifier(&rest[1..], &mut out)?;
        } else if c.is_whitespace() {
            rest = rest.trim_start();
            out.push(Item::Space);
        } else {
            let end = rest
                .find(|c: char| c.is_whitespace() || c == '%')
                .unwrap_or(rest.len());
            out.push(Item::Literal(&rest[..end]));
            rest = &rest[end..];
        }
    }
    Some(out)
}

fn take(s: &mut &str) -> Option<char> {
    let c = s.chars().next()?;
    *s = &s[c.len_utf8()..];
    Some(c)
}

/// One specifier after its `%`, pushed to `out`; what follows it.
fn specifier<'a>(mut rest: &'a str, out: &mut Vec<Item<'a>>) -> Option<&'a str> {
    use Fixed as F;
    use Item::{Literal, Space};
    use Numeric as N;
    let num = Item::Numeric;
    let fixed = Item::Fixed;

    let mut spec = take(&mut rest)?;
    // `%-d`, `%_d`, `%0d` change only how a number is written.
    let padded = matches!(spec, '-' | '0' | '_');
    let alternate = spec == '#';
    if padded || alternate {
        spec = take(&mut rest)?;
    }
    if alternate && spec != 'z' {
        return None;
    }
    let time = [
        num(N::Hour),
        Literal(":"),
        num(N::Minute),
        Literal(":"),
        num(N::Second),
    ];
    let expanded: Vec<Item<'a>> = match spec {
        'A' => vec![fixed(F::LongWeekdayName)],
        'B' => vec![fixed(F::LongMonthName)],
        'C' => vec![num(N::YearDiv100)],
        'D' | 'x' => vec![
            num(N::Month),
            Literal("/"),
            num(N::Day),
            Literal("/"),
            num(N::YearMod100),
        ],
        'F' => vec![
            num(N::Year),
            Literal("-"),
            num(N::Month),
            Literal("-"),
            num(N::Day),
        ],
        'G' => vec![num(N::IsoYear)],
        'H' | 'k' => vec![num(N::Hour)],
        'I' | 'l' => vec![num(N::Hour12)],
        'M' => vec![num(N::Minute)],
        'P' | 'p' => vec![fixed(F::AmPm)],
        'R' => vec![num(N::Hour), Literal(":"), num(N::Minute)],
        'S' => vec![num(N::Second)],
        'T' | 'X' => time.to_vec(),
        'U' => vec![num(N::WeekFromSun)],
        'V' => vec![num(N::IsoWeek)],
        'W' => vec![num(N::WeekFromMon)],
        'Y' => vec![num(N::Year)],
        'Z' => vec![fixed(F::TimezoneName)],
        'a' => vec![fixed(F::ShortWeekdayName)],
        'b' | 'h' => vec![fixed(F::ShortMonthName)],
        'c' => vec![
            fixed(F::ShortWeekdayName),
            Space,
            fixed(F::ShortMonthName),
            Space,
            num(N::Day),
            Space,
            num(N::Hour),
            Literal(":"),
            num(N::Minute),
            Literal(":"),
            num(N::Second),
            Space,
            num(N::Year),
        ],
        'd' | 'e' => vec![num(N::Day)],
        'f' => vec![num(N::Nanosecond)],
        'g' => vec![num(N::IsoYearMod100)],
        'j' => vec![num(N::Ordinal)],
        'm' => vec![num(N::Month)],
        'n' | 't' => vec![Space],
        'q' => vec![num(N::Quarter)],
        'r' => vec![
            num(N::Hour12),
            Literal(":"),
            num(N::Minute),
            Literal(":"),
            num(N::Second),
            Space,
            fixed(F::AmPm),
        ],
        's' => vec![num(N::Timestamp)],
        'u' => vec![num(N::WeekdayFromMon)],
        'v' => vec![
            num(N::Day),
            Literal("-"),
            fixed(F::ShortMonthName),
            Literal("-"),
            num(N::Year),
        ],
        'w' => vec![num(N::NumDaysFromSun)],
        'y' => vec![num(N::YearMod100)],
        'z' if alternate => vec![fixed(F::TimezoneOffsetPermissive)],
        'z' => vec![fixed(F::TimezoneOffset)],
        '+' => vec![fixed(F::Rfc3339)],
        ':' => {
            let colons = ["::z", ":z", "z"]
                .into_iter()
                .find(|tail| rest.starts_with(tail))?;
            rest = &rest[colons.len()..];
            vec![fixed(F::TimezoneOffset)]
        }
        '.' => match take(&mut rest)? {
            'f' => vec![fixed(F::Fraction)],
            digits @ ('3' | '6' | '9') => {
                if take(&mut rest)? != 'f' {
                    return None;
                }
                vec![fixed(F::FractionDigits(digit_count(digits)))]
            }
            _ => return None,
        },
        digits @ ('3' | '6' | '9') => {
            if take(&mut rest)? != 'f' {
                return None;
            }
            vec![fixed(F::FractionNoDot(digit_count(digits)))]
        }
        '%' => vec![Literal("%")],
        _ => return None,
    };
    // A padding flag fits only a specifier that is a single number.
    if padded && !matches!(expanded.as_slice(), [Item::Numeric(_)]) {
        return None;
    }
    out.extend(expanded);
    Some(rest)
}

fn digit_count(digit: char) -> usize {
    match digit {
        '3' => 3,
        '6' => 6,
        _ => 9,
    }
}

// ---- reading the text ------------------------------------------------------

/// Why the text does not read; only whether a step failed, and for the
/// timestamp fallback which kind, changes what the caller gets.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Error {
    Invalid,
    TooShort,
    OutOfRange,
    Impossible,
    NotEnough,
}

type Res<T> = Result<T, Error>;
type Scan<'a, T> = Res<(&'a str, T)>;

/// chrono's `parse_internal`: the items in order; what is left of `s`.
fn parse_items<'a>(parsed: &mut Parsed, mut s: &'a str, items: &[Item<'_>]) -> Res<&'a str> {
    for item in items {
        match *item {
            Item::Literal(prefix) => {
                if s.len() < prefix.len() {
                    return Err(Error::TooShort);
                }
                s = s.strip_prefix(prefix).ok_or(Error::Invalid)?;
            }
            Item::Space => s = s.trim_start(),
            Item::Numeric(numeric) => s = parse_numeric(parsed, s, numeric)?,
            Item::Fixed(fixed) => s = parse_fixed(parsed, s, fixed)?,
        }
    }
    Ok(s)
}

fn parse_numeric<'a>(parsed: &mut Parsed, s: &'a str, numeric: Numeric) -> Res<&'a str> {
    use Numeric as N;
    let (width, signed) = match numeric {
        N::Year | N::IsoYear => (4, true),
        N::YearDiv100
        | N::YearMod100
        | N::IsoYearMod100
        | N::Month
        | N::Day
        | N::WeekFromSun
        | N::WeekFromMon
        | N::IsoWeek
        | N::Hour
        | N::Hour12
        | N::Minute
        | N::Second => (2, false),
        N::Quarter | N::NumDaysFromSun | N::WeekdayFromMon => (1, false),
        N::Ordinal => (3, false),
        N::Nanosecond => (9, false),
        N::Timestamp => (usize::MAX, false),
    };
    let s = s.trim_start();
    let (s, v) = if signed && let Some(digits) = s.strip_prefix('-') {
        let (s, v) = number(digits, 1, usize::MAX)?;
        (s, 0i64.checked_sub(v).ok_or(Error::OutOfRange)?)
    } else if signed && let Some(digits) = s.strip_prefix('+') {
        number(digits, 1, usize::MAX)?
    } else {
        number(s, 1, width)?
    };
    match numeric {
        N::Year => parsed.set_year(v)?,
        N::YearDiv100 => parsed.set_year_div_100(v)?,
        N::YearMod100 => parsed.set_year_mod_100(v)?,
        N::IsoYear => parsed.set_isoyear(v)?,
        N::IsoYearMod100 => parsed.set_isoyear_mod_100(v)?,
        N::Quarter => set_in(&mut parsed.quarter, v, 1..=4)?,
        N::Month => set_in(&mut parsed.month, v, 1..=12)?,
        N::Day => set_in(&mut parsed.day, v, 1..=31)?,
        N::WeekFromSun => set_in(&mut parsed.week_from_sun, v, 0..=53)?,
        N::WeekFromMon => set_in(&mut parsed.week_from_mon, v, 0..=53)?,
        N::IsoWeek => set_in(&mut parsed.isoweek, v, 1..=53)?,
        N::NumDaysFromSun => {
            let day = i8::try_from(v).map_err(|_| Error::OutOfRange)?;
            let weekday = Weekday::from_sunday_zero_offset(day).map_err(|_| Error::OutOfRange)?;
            set_consistent(&mut parsed.weekday, weekday)?;
        }
        N::WeekdayFromMon => {
            let day = i8::try_from(v).map_err(|_| Error::OutOfRange)?;
            let weekday = Weekday::from_monday_one_offset(day).map_err(|_| Error::OutOfRange)?;
            set_consistent(&mut parsed.weekday, weekday)?;
        }
        N::Ordinal => set_in(&mut parsed.ordinal, v, 1..=366)?,
        N::Hour => parsed.set_hour(v)?,
        N::Hour12 => parsed.set_hour12(v)?,
        N::Minute => set_in(&mut parsed.minute, v, 0..=59)?,
        N::Second => set_in(&mut parsed.second, v, 0..=60)?,
        N::Nanosecond => set_in(&mut parsed.nanosecond, v, 0..=999_999_999)?,
        N::Timestamp => set_consistent(&mut parsed.timestamp, v)?,
    }
    Ok(s)
}

fn parse_fixed<'a>(parsed: &mut Parsed, s: &'a str, fixed: Fixed) -> Res<&'a str> {
    match fixed {
        Fixed::ShortMonthName => {
            let (s, month0) = short_month0(s)?;
            set_in(&mut parsed.month, i64::from(month0) + 1, 1..=12)?;
            Ok(s)
        }
        Fixed::LongMonthName => {
            let (s, month0) = short_or_long_month0(s)?;
            set_in(&mut parsed.month, i64::from(month0) + 1, 1..=12)?;
            Ok(s)
        }
        Fixed::ShortWeekdayName => {
            let (s, weekday) = short_weekday(s)?;
            set_consistent(&mut parsed.weekday, weekday)?;
            Ok(s)
        }
        Fixed::LongWeekdayName => {
            let (s, weekday) = short_or_long_weekday(s)?;
            set_consistent(&mut parsed.weekday, weekday)?;
            Ok(s)
        }
        Fixed::AmPm => {
            let bytes = s.as_bytes();
            if bytes.len() < 2 {
                return Err(Error::TooShort);
            }
            let pm = match (bytes[0] | 32, bytes[1] | 32) {
                (b'a', b'm') => false,
                (b'p', b'm') => true,
                _ => return Err(Error::Invalid),
            };
            set_consistent(&mut parsed.hour_div_12, u32::from(pm))?;
            Ok(&s[2..])
        }
        Fixed::Fraction => match s.strip_prefix('.') {
            Some(digits) => {
                let (s, nano) = nanosecond(digits)?;
                set_in(&mut parsed.nanosecond, nano, 0..=999_999_999)?;
                Ok(s)
            }
            None => Ok(s),
        },
        Fixed::FractionDigits(count) => match s.strip_prefix('.') {
            Some(digits) => {
                let (s, nano) = nanosecond_fixed(digits, count)?;
                set_in(&mut parsed.nanosecond, nano, 0..=999_999_999)?;
                Ok(s)
            }
            None => Ok(s),
        },
        Fixed::FractionNoDot(count) => {
            if s.len() < count {
                return Err(Error::TooShort);
            }
            let (s, nano) = nanosecond_fixed(s, count)?;
            set_in(&mut parsed.nanosecond, nano, 0..=999_999_999)?;
            Ok(s)
        }
        Fixed::TimezoneName => Ok(s.trim_start_matches(|c: char| !c.is_whitespace())),
        Fixed::TimezoneOffset | Fixed::TimezoneOffsetPermissive => {
            let permissive = matches!(fixed, Fixed::TimezoneOffsetPermissive);
            let (s, offset) = timezone_offset(s.trim_start(), permissive, permissive)?;
            set_consistent(&mut parsed.offset, offset)?;
            Ok(s)
        }
        Fixed::Rfc3339 => rfc3339_relaxed(parsed, s),
    }
}

/// chrono's `parse_rfc3339_relaxed`, behind `%+`.
fn rfc3339_relaxed<'a>(parsed: &mut Parsed, s: &'a str) -> Res<&'a str> {
    use Item::{Literal, Space};
    use Numeric as N;
    const DATE: [Item<'static>; 7] = [
        Item::Numeric(N::Year),
        Space,
        Literal("-"),
        Item::Numeric(N::Month),
        Space,
        Literal("-"),
        Item::Numeric(N::Day),
    ];
    const TIME: [Item<'static>; 9] = [
        Item::Numeric(N::Hour),
        Space,
        Literal(":"),
        Item::Numeric(N::Minute),
        Space,
        Literal(":"),
        Item::Numeric(N::Second),
        Item::Fixed(Fixed::Fraction),
        Space,
    ];
    let s = parse_items(parsed, s, &DATE)?;
    let s = match s.as_bytes().first() {
        Some(b't' | b'T' | b' ') => &s[1..],
        Some(_) => return Err(Error::Invalid),
        None => return Err(Error::TooShort),
    };
    let s = parse_items(parsed, s, &TIME)?.trim_start();
    let (s, offset) = match s.as_bytes() {
        [a, b, c, ..] if [*a, *b, *c].eq_ignore_ascii_case(b"UTC") => (&s[3..], 0),
        _ => timezone_offset(s, true, false)?,
    };
    set_consistent(&mut parsed.offset, offset)?;
    Ok(s)
}

// ---- scanning, chrono's `format/scan.rs` -----------------------------------

/// `min` to `max` ASCII digits; more are left over.
fn number(s: &str, min: usize, max: usize) -> Scan<'_, i64> {
    let bytes = s.as_bytes();
    if bytes.len() < min {
        return Err(Error::TooShort);
    }
    let mut n = 0i64;
    for (i, &c) in bytes.iter().take(max).enumerate() {
        if !c.is_ascii_digit() {
            return if i < min {
                Err(Error::Invalid)
            } else {
                Ok((&s[i..], n))
            };
        }
        n = n
            .checked_mul(10)
            .and_then(|n| n.checked_add(i64::from(c - b'0')))
            .ok_or(Error::OutOfRange)?;
    }
    Ok((&s[max.min(bytes.len())..], n))
}

const SCALE: [i64; 10] = [
    0,
    100_000_000,
    10_000_000,
    1_000_000,
    100_000,
    10_000,
    1_000,
    100,
    10,
    1,
];

/// One to nine digits of a fraction, in nanoseconds; further digits skipped.
fn nanosecond(s: &str) -> Scan<'_, i64> {
    let (rest, v) = number(s, 1, 9)?;
    let v = v * SCALE[s.len() - rest.len()];
    Ok((rest.trim_start_matches(|c: char| c.is_ascii_digit()), v))
}

/// Exactly `digits` digits of a fraction, in nanoseconds.
fn nanosecond_fixed(s: &str, digits: usize) -> Scan<'_, i64> {
    let (s, v) = number(s, digits, digits)?;
    Ok((s, v * SCALE[digits]))
}

/// Months by their first three letters, any case.
fn short_month0(s: &str) -> Scan<'_, u8> {
    let bytes = s.as_bytes();
    if bytes.len() < 3 {
        return Err(Error::TooShort);
    }
    let month0 = match [bytes[0] | 32, bytes[1] | 32, bytes[2] | 32] {
        [b'j', b'a', b'n'] => 0,
        [b'f', b'e', b'b'] => 1,
        [b'm', b'a', b'r'] => 2,
        [b'a', b'p', b'r'] => 3,
        [b'm', b'a', b'y'] => 4,
        [b'j', b'u', b'n'] => 5,
        [b'j', b'u', b'l'] => 6,
        [b'a', b'u', b'g'] => 7,
        [b's', b'e', b'p'] => 8,
        [b'o', b'c', b't'] => 9,
        [b'n', b'o', b'v'] => 10,
        [b'd', b'e', b'c'] => 11,
        _ => return Err(Error::Invalid),
    };
    Ok((&s[3..], month0))
}

/// Weekdays by their first three letters, any case.
fn short_weekday(s: &str) -> Scan<'_, Weekday> {
    let bytes = s.as_bytes();
    if bytes.len() < 3 {
        return Err(Error::TooShort);
    }
    let weekday = match [bytes[0] | 32, bytes[1] | 32, bytes[2] | 32] {
        [b'm', b'o', b'n'] => Weekday::Monday,
        [b't', b'u', b'e'] => Weekday::Tuesday,
        [b'w', b'e', b'd'] => Weekday::Wednesday,
        [b't', b'h', b'u'] => Weekday::Thursday,
        [b'f', b'r', b'i'] => Weekday::Friday,
        [b's', b'a', b't'] => Weekday::Saturday,
        [b's', b'u', b'n'] => Weekday::Sunday,
        _ => return Err(Error::Invalid),
    };
    Ok((&s[3..], weekday))
}

/// The rest of `name` after its first three letters, skipped when it follows.
fn skip_suffix<'a>(s: &'a str, suffix: &str) -> &'a str {
    match s.get(..suffix.len()) {
        Some(head) if head.eq_ignore_ascii_case(suffix) => &s[suffix.len()..],
        _ => s,
    }
}

/// A short month name, or a long one, which wins when both fit.
fn short_or_long_month0(s: &str) -> Scan<'_, u8> {
    const SUFFIXES: [&str; 12] = [
        "uary", "ruary", "ch", "il", "", "e", "y", "ust", "tember", "ober", "ember", "ember",
    ];
    let (s, month0) = short_month0(s)?;
    Ok((skip_suffix(s, SUFFIXES[usize::from(month0)]), month0))
}

/// A short weekday name, or a long one, which wins when both fit.
fn short_or_long_weekday(s: &str) -> Scan<'_, Weekday> {
    const SUFFIXES: [&str; 7] = ["day", "sday", "nesday", "rsday", "day", "urday", "day"];
    let (s, weekday) = short_weekday(s)?;
    let index = usize::try_from(weekday.to_monday_zero_offset()).unwrap_or(0);
    Ok((skip_suffix(s, SUFFIXES[index]), weekday))
}

/// chrono's `scan::timezone_offset` with colons or spaces allowed between
/// hours and minutes and U+2212 MINUS SIGN as a minus; `zulu` takes `Z`,
/// `missing_minutes` takes `+HH` at the end of the text.
fn timezone_offset(mut s: &str, zulu: bool, missing_minutes: bool) -> Scan<'_, i32> {
    if zulu && let Some(b'Z' | b'z') = s.as_bytes().first() {
        return Ok((&s[1..], 0));
    }
    let negative = match take(&mut s) {
        Some('+') => false,
        Some('-' | '\u{2212}') => true,
        Some(_) => return Err(Error::Invalid),
        None => return Err(Error::TooShort),
    };
    let hours = match s.as_bytes() {
        [h1 @ b'0'..=b'9', h2 @ b'0'..=b'9', ..] => i32::from((h1 - b'0') * 10 + (h2 - b'0')),
        [_, _, ..] => return Err(Error::Invalid),
        _ => return Err(Error::TooShort),
    };
    s = s[2..].trim_start_matches(|c: char| c == ':' || c.is_whitespace());
    let minutes = match s.as_bytes() {
        [m1 @ b'0'..=b'5', m2 @ b'0'..=b'9', ..] => i32::from((m1 - b'0') * 10 + (m2 - b'0')),
        [b'6'..=b'9', b'0'..=b'9', ..] => return Err(Error::OutOfRange),
        [_, _, ..] => return Err(Error::Invalid),
        _ if missing_minutes => 0,
        _ => return Err(Error::TooShort),
    };
    s = match s.len() {
        0 => s,
        1 => return Err(Error::TooShort),
        // Two digits were read above.
        _ => &s[2..],
    };
    let secs = hours * 3600 + minutes * 60;
    Ok((s, if negative { -secs } else { secs }))
}

// ---- the fields, chrono's `format/parsed.rs` -------------------------------

#[derive(Clone, Debug, Default)]
struct Parsed {
    year: Option<i32>,
    year_div_100: Option<i32>,
    year_mod_100: Option<i32>,
    isoyear: Option<i32>,
    isoyear_mod_100: Option<i32>,
    quarter: Option<u32>,
    month: Option<u32>,
    week_from_sun: Option<u32>,
    week_from_mon: Option<u32>,
    isoweek: Option<u32>,
    weekday: Option<Weekday>,
    ordinal: Option<u32>,
    day: Option<u32>,
    hour_div_12: Option<u32>,
    hour_mod_12: Option<u32>,
    minute: Option<u32>,
    second: Option<u32>,
    nanosecond: Option<u32>,
    timestamp: Option<i64>,
    offset: Option<i32>,
}

/// A field read twice must read the same.
fn set_consistent<T: PartialEq>(old: &mut Option<T>, new: T) -> Res<()> {
    match old {
        Some(old) if *old != new => Err(Error::Impossible),
        _ => {
            *old = Some(new);
            Ok(())
        }
    }
}

fn set_in(field: &mut Option<u32>, v: i64, range: std::ops::RangeInclusive<i64>) -> Res<()> {
    if !range.contains(&v) {
        return Err(Error::OutOfRange);
    }
    set_consistent(field, u32::try_from(v).map_err(|_| Error::OutOfRange)?)
}

fn to_i32(v: i64) -> Res<i32> {
    i32::try_from(v).map_err(|_| Error::OutOfRange)
}

impl Parsed {
    fn set_year(&mut self, v: i64) -> Res<()> {
        set_consistent(&mut self.year, to_i32(v)?)
    }

    fn set_year_div_100(&mut self, v: i64) -> Res<()> {
        if v < 0 {
            return Err(Error::OutOfRange);
        }
        set_consistent(&mut self.year_div_100, to_i32(v)?)
    }

    fn set_year_mod_100(&mut self, v: i64) -> Res<()> {
        if !(0..100).contains(&v) {
            return Err(Error::OutOfRange);
        }
        set_consistent(&mut self.year_mod_100, to_i32(v)?)
    }

    fn set_isoyear(&mut self, v: i64) -> Res<()> {
        set_consistent(&mut self.isoyear, to_i32(v)?)
    }

    fn set_isoyear_mod_100(&mut self, v: i64) -> Res<()> {
        if !(0..100).contains(&v) {
            return Err(Error::OutOfRange);
        }
        set_consistent(&mut self.isoyear_mod_100, to_i32(v)?)
    }

    fn set_hour12(&mut self, v: i64) -> Res<()> {
        if !(1..=12).contains(&v) {
            return Err(Error::OutOfRange);
        }
        set_in(&mut self.hour_mod_12, v % 12, 0..=11)
    }

    fn set_hour(&mut self, v: i64) -> Res<()> {
        if !(0..=23).contains(&v) {
            return Err(Error::OutOfRange);
        }
        set_in(&mut self.hour_div_12, v / 12, 0..=1)?;
        set_in(&mut self.hour_mod_12, v % 12, 0..=11)
    }

    /// The date: from year, month and day; year and day of the year; year,
    /// week and weekday; or ISO year, week and weekday. Every other field
    /// given must agree with it.
    fn to_naive_date(&self) -> Res<Date> {
        let given_year = resolve_year(self.year, self.year_div_100, self.year_mod_100)?;
        let given_isoyear = resolve_year(self.isoyear, None, self.isoyear_mod_100)?;

        let verify_ymd = |date: Date| {
            let year = i32::from(date.year());
            let (div, rem) = if year >= 0 {
                (Some(year / 100), Some(year % 100))
            } else {
                (None, None)
            };
            self.year.unwrap_or(year) == year
                && self.year_div_100.or(div) == div
                && self.year_mod_100.or(rem) == rem
                && self.month.unwrap_or(month_of(date)) == month_of(date)
                && self.day.unwrap_or(day_of(date)) == day_of(date)
        };
        let verify_isoweekdate = |date: Date| {
            let week = date.iso_week_date();
            let isoyear = i32::from(week.year());
            let rem = (isoyear >= 0).then_some(isoyear % 100);
            let isoweek = u32::try_from(week.week()).unwrap_or(0);
            self.isoyear.unwrap_or(isoyear) == isoyear
                && self.isoyear_mod_100.or(rem) == rem
                && self.isoweek.unwrap_or(isoweek) == isoweek
                && self.weekday.unwrap_or(date.weekday()) == date.weekday()
        };
        let verify_ordinal = |date: Date| {
            let ordinal = u32::try_from(date.day_of_year()).unwrap_or(0);
            let from_sun = weeks_from(date, Weekday::Sunday);
            let from_mon = weeks_from(date, Weekday::Monday);
            self.ordinal.unwrap_or(ordinal) == ordinal
                && self.week_from_sun.map_or(from_sun, as_i32) == from_sun
                && self.week_from_mon.map_or(from_mon, as_i32) == from_mon
        };

        let (verified, date) = match (given_year, given_isoyear, self) {
            (
                Some(year),
                _,
                Parsed {
                    month: Some(month),
                    day: Some(day),
                    ..
                },
            ) => {
                let date =
                    ymd(year.into(), (*month).into(), (*day).into()).ok_or(Error::OutOfRange)?;
                (verify_isoweekdate(date) && verify_ordinal(date), date)
            }
            (
                Some(year),
                _,
                Parsed {
                    ordinal: Some(ordinal),
                    ..
                },
            ) => {
                let date = from_ordinal(year, *ordinal).ok_or(Error::OutOfRange)?;
                let ok = verify_ymd(date) && verify_isoweekdate(date) && verify_ordinal(date);
                (ok, date)
            }
            (
                Some(year),
                _,
                Parsed {
                    week_from_sun: Some(week),
                    weekday: Some(weekday),
                    ..
                },
            ) => {
                let date = resolve_week_date(year, *week, *weekday, Weekday::Sunday)?;
                let ok = verify_ymd(date) && verify_isoweekdate(date) && verify_ordinal(date);
                (ok, date)
            }
            (
                Some(year),
                _,
                Parsed {
                    week_from_mon: Some(week),
                    weekday: Some(weekday),
                    ..
                },
            ) => {
                let date = resolve_week_date(year, *week, *weekday, Weekday::Monday)?;
                let ok = verify_ymd(date) && verify_isoweekdate(date) && verify_ordinal(date);
                (ok, date)
            }
            (
                _,
                Some(isoyear),
                Parsed {
                    isoweek: Some(isoweek),
                    weekday: Some(weekday),
                    ..
                },
            ) => {
                let year = i16::try_from(isoyear).map_err(|_| Error::OutOfRange)?;
                let week = i8::try_from(*isoweek).map_err(|_| Error::OutOfRange)?;
                let date = ISOWeekDate::new(year, week, *weekday)
                    .map_err(|_| Error::OutOfRange)?
                    .date();
                (verify_ymd(date) && verify_ordinal(date), date)
            }
            _ => return Err(Error::NotEnough),
        };

        if !verified {
            return Err(Error::Impossible);
        }
        if let Some(quarter) = self.quarter
            && quarter != (month_of(date) - 1) / 3 + 1
        {
            return Err(Error::Impossible);
        }
        Ok(date)
    }

    /// The time of day: hour and minute at least; seconds default to zero,
    /// a fraction needs the seconds. A leap second reads as `:59`.
    fn to_naive_time(&self) -> Res<(Time, bool)> {
        let hour_div_12 = match self.hour_div_12 {
            Some(v @ 0..=1) => v,
            Some(_) => return Err(Error::OutOfRange),
            None => return Err(Error::NotEnough),
        };
        let hour_mod_12 = match self.hour_mod_12 {
            Some(v @ 0..=11) => v,
            Some(_) => return Err(Error::OutOfRange),
            None => return Err(Error::NotEnough),
        };
        let minute = match self.minute {
            Some(v @ 0..=59) => v,
            Some(_) => return Err(Error::OutOfRange),
            None => return Err(Error::NotEnough),
        };
        let (second, leap) = match self.second.unwrap_or(0) {
            v @ 0..=59 => (v, false),
            60 => (59, true),
            _ => return Err(Error::OutOfRange),
        };
        let nano = match self.nanosecond {
            Some(v @ 0..=999_999_999) if self.second.is_some() => v,
            Some(0..=999_999_999) => return Err(Error::NotEnough),
            Some(_) => return Err(Error::OutOfRange),
            None => 0,
        };
        let narrow = |v: u32| i8::try_from(v).map_err(|_| Error::OutOfRange);
        let time = Time::new(
            narrow(hour_div_12 * 12 + hour_mod_12)?,
            narrow(minute)?,
            narrow(second)?,
            i32::try_from(nano).map_err(|_| Error::OutOfRange)?,
        )
        .map_err(|_| Error::OutOfRange)?;
        Ok((time, leap))
    }

    /// Date and time, from their fields or from a Unix timestamp read at
    /// `offset` seconds east of UTC; a timestamp given with the fields must
    /// agree with them.
    fn to_naive_datetime_with_offset(&self, offset: i32) -> Res<Local> {
        let date = self.to_naive_date();
        let time = self.to_naive_time();
        if let (Ok(date), Ok((time, leap))) = (date, time) {
            let dt = date.to_datetime(time);
            let timestamp = unix_of(dt) - i64::from(offset);
            if let Some(given) = self.timestamp
                && given != timestamp
                && !(leap && given == timestamp + 1)
            {
                return Err(Error::Impossible);
            }
            return Ok(Local { dt, leap });
        }
        let Some(timestamp) = self.timestamp else {
            date?;
            time?;
            return Err(Error::NotEnough);
        };
        // A date or time that is wrong already stays wrong.
        match (date, time) {
            (Err(Error::OutOfRange), _) | (_, Err(Error::OutOfRange)) => {
                return Err(Error::OutOfRange);
            }
            (Err(Error::Impossible), _) | (_, Err(Error::Impossible)) => {
                return Err(Error::Impossible);
            }
            _ => {}
        }
        // Fill year, day of the year, hour, minute and second from the
        // timestamp, so the fields given are checked against it.
        let ts = timestamp
            .checked_add(i64::from(offset))
            .ok_or(Error::OutOfRange)?;
        let mut dt = civil_of_unix(ts).ok_or(Error::OutOfRange)?;
        let mut parsed = self.clone();
        if parsed.second == Some(60) {
            match dt.second() {
                59 => {}
                0 => dt = dt.checked_sub(1.second()).map_err(|_| Error::OutOfRange)?,
                _ => return Err(Error::Impossible),
            }
        } else {
            set_in(&mut parsed.second, dt.second().into(), 0..=60)?;
        }
        parsed.set_year(dt.year().into())?;
        set_in(&mut parsed.ordinal, dt.day_of_year().into(), 1..=366)?;
        parsed.set_hour(dt.hour().into())?;
        set_in(&mut parsed.minute, dt.minute().into(), 0..=59)?;
        let date = parsed.to_naive_date()?;
        let (time, leap) = parsed.to_naive_time()?;
        Ok(Local {
            dt: date.to_datetime(time),
            leap,
        })
    }

    /// Date, time and offset; a Unix timestamp without an offset is read at
    /// UTC. chrono's `FixedOffset` takes offsets strictly within a day.
    fn to_datetime(&self) -> Res<WithOffset> {
        let offset_secs = match (self.offset, self.timestamp) {
            (Some(offset), _) => offset,
            (None, Some(_)) => 0,
            (None, None) => return Err(Error::NotEnough),
        };
        let local = self.to_naive_datetime_with_offset(offset_secs)?;
        if offset_secs.unsigned_abs() >= 86_400 {
            return Err(Error::OutOfRange);
        }
        Ok(WithOffset { local, offset_secs })
    }
}

/// The year from a full year and/or its century and two last digits; two
/// digits alone are 1970..=2069.
fn resolve_year(y: Option<i32>, q: Option<i32>, r: Option<i32>) -> Res<Option<i32>> {
    match (y, q, r) {
        (y, None, None) => Ok(y),
        (Some(y), q, r @ (Some(0..=99) | None)) => {
            if y < 0 {
                return Err(Error::Impossible);
            }
            let (q_, r_) = (y / 100, y % 100);
            if q.unwrap_or(q_) == q_ && r.unwrap_or(r_) == r_ {
                Ok(Some(y))
            } else {
                Err(Error::Impossible)
            }
        }
        (None, Some(q), Some(r @ 0..=99)) => {
            if q < 0 {
                return Err(Error::Impossible);
            }
            let y = q.checked_mul(100).and_then(|v| v.checked_add(r));
            Ok(Some(y.ok_or(Error::OutOfRange)?))
        }
        (None, None, Some(r @ 0..=99)) => Ok(Some(r + if r < 70 { 2000 } else { 1900 })),
        (None, Some(_), None) => Err(Error::NotEnough),
        (_, _, Some(_)) => Err(Error::OutOfRange),
    }
}

fn month_of(date: Date) -> u32 {
    u32::try_from(date.month()).unwrap_or(0)
}

fn day_of(date: Date) -> u32 {
    u32::try_from(date.day()).unwrap_or(0)
}

fn as_i32(v: u32) -> i32 {
    i32::try_from(v).unwrap_or(i32::MAX)
}

/// The number of the week holding `date`, weeks starting on `day` and week 1
/// starting on the year's first `day`.
fn weeks_from(date: Date, day: Weekday) -> i32 {
    (i32::from(date.day_of_year()) - i32::from(date.weekday().since(day)) + 6) / 7
}

/// Day `ordinal` of `year`, 1-based.
fn from_ordinal(year: i32, ordinal: u32) -> Option<Date> {
    let first = ymd(year.into(), 1, 1)?;
    let day = i16::try_from(ordinal).ok()?;
    first.with().day_of_year(day).build().ok()
}

/// chrono's `resolve_week_date`.
fn resolve_week_date(year: i32, week: u32, weekday: Weekday, start: Weekday) -> Res<Date> {
    if week > 53 {
        return Err(Error::OutOfRange);
    }
    let first = from_ordinal(year, 1).ok_or(Error::OutOfRange)?;
    let first_week_start = 1 + i32::from(start.since(first.weekday()));
    let ordinal = first_week_start + (as_i32(week) - 1) * 7 + i32::from(weekday.since(start));
    let ordinal = u32::try_from(ordinal).map_err(|_| Error::Impossible)?;
    if ordinal == 0 {
        return Err(Error::Impossible);
    }
    from_ordinal(year, ordinal).ok_or(Error::Impossible)
}

const EPOCH: Date = Date::constant(1970, 1, 1);
const SECONDS_PER_DAY: i64 = 86_400;

/// Seconds from the Unix epoch to `dt` read as UTC.
fn unix_of(dt: DateTime) -> i64 {
    days_between(EPOCH, dt.date()) * SECONDS_PER_DAY
        + i64::from(dt.hour()) * 3600
        + i64::from(dt.minute()) * 60
        + i64::from(dt.second())
}

/// The UTC wall clock `ts` seconds after the Unix epoch; `None` past jiff's
/// calendar.
fn civil_of_unix(ts: i64) -> Option<DateTime> {
    let date = add_days(EPOCH, ts.div_euclid(SECONDS_PER_DAY))?;
    let secs = ts.rem_euclid(SECONDS_PER_DAY);
    let narrow = |v: i64| i8::try_from(v).ok();
    let time = Time::new(
        narrow(secs / 3600)?,
        narrow(secs / 60 % 60)?,
        narrow(secs % 60)?,
        0,
    )
    .ok()?;
    Some(date.to_datetime(time))
}
