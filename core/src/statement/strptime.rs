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

use crate::when::{ParseError, add_days, days_between, hms, scan, ymd};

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
enum Fixed {
    /// `%b`, or `%B`, which also takes the long name.
    MonthName {
        long: bool,
    },
    /// `%a`, or `%A`, which also takes the long name.
    WeekdayName {
        long: bool,
    },
    AmPm,
    /// `%.f`: a dot and one to nine digits, or nothing.
    Fraction,
    /// `%.3f`, `%.6f`, `%.9f`: a dot and exactly that many digits, or nothing.
    FractionDigits(usize),
    /// `%3f`, `%6f`, `%9f`: exactly that many digits.
    FractionNoDot(usize),
    /// `%Z`: skipped up to the next whitespace.
    TimezoneName,
    /// `%z`, `%:z`, `%::z`, `%:::z`: all read `+HH:MM` and `+HHMM` alike;
    /// `permissive`, `%#z`, also `Z` and `+HH`.
    TimezoneOffset {
        permissive: bool,
    },
    /// `%+`: chrono's relaxed RFC 3339.
    Rfc3339,
}

#[derive(Clone, Copy, Debug)]
enum Item<'a> {
    Literal(&'a str),
    /// Whitespace in the pattern: any whitespace, or none, in the text.
    Space,
    /// A number, by the letter of its specifier: see [`parse_number`].
    Number(char),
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
    let item = match spec {
        // Shorthands for a whole pattern, which take no padding flag.
        'D' | 'F' | 'R' | 'T' | 'X' | 'c' | 'r' | 'v' | 'x' if padded => return None,
        'D' | 'x' => return expand("%m/%d/%y", rest, out),
        'F' => return expand("%Y-%m-%d", rest, out),
        'R' => return expand("%H:%M", rest, out),
        'T' | 'X' => return expand("%H:%M:%S", rest, out),
        'c' => return expand("%a %b %d %H:%M:%S %Y", rest, out),
        'r' => return expand("%I:%M:%S %p", rest, out),
        'v' => return expand("%d-%b-%Y", rest, out),
        'C' | 'G' | 'H' | 'I' | 'M' | 'S' | 'U' | 'V' | 'W' | 'Y' | 'd' | 'f' | 'g' | 'j' | 'm'
        | 'q' | 's' | 'u' | 'w' | 'y' => Item::Number(spec),
        'e' => Item::Number('d'),
        'k' => Item::Number('H'),
        'l' => Item::Number('I'),
        'A' | 'a' => Item::Fixed(Fixed::WeekdayName { long: spec == 'A' }),
        'B' | 'b' | 'h' => Item::Fixed(Fixed::MonthName { long: spec == 'B' }),
        'P' | 'p' => Item::Fixed(Fixed::AmPm),
        'Z' => Item::Fixed(Fixed::TimezoneName),
        'z' => Item::Fixed(Fixed::TimezoneOffset {
            permissive: alternate,
        }),
        ':' => {
            rest = ["::z", ":z", "z"]
                .iter()
                .find_map(|tail| rest.strip_prefix(tail))?;
            Item::Fixed(Fixed::TimezoneOffset { permissive: false })
        }
        '+' => Item::Fixed(Fixed::Rfc3339),
        '.' => match take(&mut rest)? {
            'f' => Item::Fixed(Fixed::Fraction),
            digit => Item::Fixed(Fixed::FractionDigits(digit_count(digit, &mut rest)?)),
        },
        '3' | '6' | '9' => Item::Fixed(Fixed::FractionNoDot(digit_count(spec, &mut rest)?)),
        'n' | 't' => Item::Space,
        '%' => Item::Literal("%"),
        _ => return None,
    };
    // A padding flag fits only a specifier that is a single number.
    if padded && !matches!(item, Item::Number(_)) {
        return None;
    }
    out.push(item);
    Some(rest)
}

/// The items of the `shorthand` a specifier stands for, pushed to `out`.
fn expand<'a>(shorthand: &'a str, rest: &'a str, out: &mut Vec<Item<'a>>) -> Option<&'a str> {
    out.extend(items(shorthand)?);
    Some(rest)
}

/// The count `digit` gives before the `f` that must follow: 3, 6 or 9.
fn digit_count(digit: char, rest: &mut &str) -> Option<usize> {
    let count = match digit {
        '3' => 3,
        '6' => 6,
        '9' => 9,
        _ => return None,
    };
    (take(rest)? == 'f').then_some(count)
}

// ---- reading the text ------------------------------------------------------

/// Why the text does not read; only whether a step failed, and for the
/// timestamp fallback which kind, changes what the caller gets.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Error {
    /// The text does not follow the pattern.
    Invalid,
    OutOfRange,
    Impossible,
    NotEnough,
}

impl From<ParseError> for Error {
    fn from(error: ParseError) -> Self {
        match error {
            ParseError::OutOfRange => Self::OutOfRange,
            _ => Self::Invalid,
        }
    }
}

type Res<T> = Result<T, Error>;

/// chrono's `parse_internal`: the items in order; what is left of `s`.
fn parse_items<'a>(parsed: &mut Parsed, mut s: &'a str, items: &[Item<'_>]) -> Res<&'a str> {
    for item in items {
        s = match *item {
            Item::Literal(prefix) => s.strip_prefix(prefix).ok_or(Error::Invalid)?,
            Item::Space => s.trim_start(),
            Item::Number(spec) => parse_number(parsed, s, spec)?,
            Item::Fixed(fixed) => parse_fixed(parsed, s, fixed)?,
        }
    }
    Ok(s)
}

fn parse_number<'a>(parsed: &mut Parsed, s: &'a str, spec: char) -> Res<&'a str> {
    let width = match spec {
        'q' | 'u' | 'w' => 1,
        'j' => 3,
        'f' => 9,
        's' => usize::MAX,
        _ => 2,
    };
    let (s, v) = match spec {
        // A year has its own scanner, for its sign.
        'Y' | 'G' => scan::year(s)?,
        _ => scan::number(s.trim_start(), 1, width)?,
    };
    match spec {
        'Y' => set_consistent(&mut parsed.year, v)?,
        'C' => set_in(&mut parsed.year_div_100, v, 0..=99)?,
        'y' => set_in(&mut parsed.year_mod_100, v, 0..=99)?,
        'G' => set_consistent(&mut parsed.isoyear, v)?,
        'g' => set_in(&mut parsed.isoyear_mod_100, v, 0..=99)?,
        'q' => set_in(&mut parsed.quarter, v, 1..=4)?,
        'm' => set_in(&mut parsed.month, v, 1..=12)?,
        'd' => set_in(&mut parsed.day, v, 1..=31)?,
        'U' => set_in(&mut parsed.week_from_sun, v, 0..=53)?,
        'W' => set_in(&mut parsed.week_from_mon, v, 0..=53)?,
        'V' => set_in(&mut parsed.isoweek, v, 1..=53)?,
        // Monday is 1 in both; Sunday is 0 in `%w` and 7 in `%u`.
        'w' if v <= 6 => set_consistent(&mut parsed.weekday, (v + 6) % 7)?,
        'u' if v >= 1 => set_in(&mut parsed.weekday, v - 1, 0..=6)?,
        'j' => set_in(&mut parsed.ordinal, v, 1..=366)?,
        'H' => parsed.set_hour(v)?,
        // Twelve o'clock is the hour zero of its half day.
        'I' if v == 12 => set_consistent(&mut parsed.hour_mod_12, 0)?,
        'I' => set_in(&mut parsed.hour_mod_12, v, 1..=11)?,
        'M' => set_in(&mut parsed.minute, v, 0..=59)?,
        'S' => set_in(&mut parsed.second, v, 0..=60)?,
        'f' => set_consistent(&mut parsed.nanosecond, v)?,
        's' => set_consistent(&mut parsed.timestamp, v)?,
        _ => return Err(Error::OutOfRange),
    }
    Ok(s)
}

fn parse_fixed<'a>(parsed: &mut Parsed, s: &'a str, fixed: Fixed) -> Res<&'a str> {
    Ok(match fixed {
        Fixed::MonthName { long } => {
            let (s, month0) = name(s, &MONTHS, long)?;
            set_consistent(&mut parsed.month, month0 + 1)?;
            s
        }
        Fixed::WeekdayName { long } => {
            let (s, weekday) = name(s, &WEEKDAYS, long)?;
            set_consistent(&mut parsed.weekday, weekday)?;
            s
        }
        Fixed::AmPm => {
            let half = s.get(..2).ok_or(Error::Invalid)?;
            let pm = half.eq_ignore_ascii_case("pm");
            if !pm && !half.eq_ignore_ascii_case("am") {
                return Err(Error::Invalid);
            }
            set_consistent(&mut parsed.hour_div_12, pm.into())?;
            &s[2..]
        }
        Fixed::Fraction => {
            let (s, nano) = scan::fraction(s)?;
            if let Some(nano) = nano {
                set_consistent(&mut parsed.nanosecond, nano)?;
            }
            s
        }
        Fixed::FractionDigits(count) => match s.strip_prefix('.') {
            Some(digits) => parse_fixed(parsed, digits, Fixed::FractionNoDot(count))?,
            None => s,
        },
        Fixed::FractionNoDot(count) => {
            let (s, nano) = scan::nanosecond_fixed(s, count)?;
            set_consistent(&mut parsed.nanosecond, nano)?;
            s
        }
        Fixed::TimezoneName => s.trim_start_matches(|c: char| !c.is_whitespace()),
        Fixed::TimezoneOffset { permissive } => {
            let (s, offset) = scan::timezone_offset(
                s.trim_start(),
                scan::colon_or_space,
                permissive,
                permissive,
            )?;
            set_consistent(&mut parsed.offset, offset)?;
            s
        }
        Fixed::Rfc3339 => {
            // The scanner has checked each field's range.
            let (s, fields) = scan::rfc3339_relaxed(s)?;
            set_consistent(&mut parsed.year, fields.year)?;
            set_consistent(&mut parsed.month, fields.month)?;
            set_consistent(&mut parsed.day, fields.day)?;
            parsed.set_hour(fields.hour)?;
            set_consistent(&mut parsed.minute, fields.minute)?;
            set_consistent(&mut parsed.second, fields.second)?;
            if let Some(nano) = fields.nano {
                set_consistent(&mut parsed.nanosecond, nano)?;
            }
            set_consistent(&mut parsed.offset, fields.offset_secs)?;
            s
        }
    })
}

// ---- names, chrono's `format/scan.rs` --------------------------------------

const MONTHS: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];
const WEEKDAYS: [&str; 7] = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
];

/// The place in `names` of the one `s` starts with, by its first three
/// letters, any case; with `long` the rest of the name is skipped when it
/// follows.
fn name<'a>(s: &'a str, names: &[&str], long: bool) -> Res<(&'a str, i64)> {
    let starts = |with: &str| {
        s.get(..with.len())
            .is_some_and(|head| head.eq_ignore_ascii_case(with))
    };
    let (index, found) = (0..)
        .zip(names)
        .find(|(_, name)| starts(&name[..3]))
        .ok_or(Error::Invalid)?;
    let read = if long && starts(found) {
        found.len()
    } else {
        3
    };
    Ok((&s[read..], index))
}

// ---- the fields, chrono's `format/parsed.rs` -------------------------------

/// What the text gave, each field within its own range.
#[derive(Clone, Debug, Default)]
struct Parsed {
    year: Option<i64>,
    year_div_100: Option<i64>,
    year_mod_100: Option<i64>,
    isoyear: Option<i64>,
    isoyear_mod_100: Option<i64>,
    quarter: Option<i64>,
    month: Option<i64>,
    week_from_sun: Option<i64>,
    week_from_mon: Option<i64>,
    isoweek: Option<i64>,
    /// Days from Monday, `0..=6`.
    weekday: Option<i64>,
    ordinal: Option<i64>,
    day: Option<i64>,
    hour_div_12: Option<i64>,
    hour_mod_12: Option<i64>,
    minute: Option<i64>,
    second: Option<i64>,
    nanosecond: Option<i64>,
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

fn set_in(field: &mut Option<i64>, v: i64, range: std::ops::RangeInclusive<i64>) -> Res<()> {
    if !range.contains(&v) {
        return Err(Error::OutOfRange);
    }
    set_consistent(field, v)
}

impl Parsed {
    fn set_hour(&mut self, v: i64) -> Res<()> {
        set_in(&mut self.hour_div_12, v / 12, 0..=1)?;
        set_in(&mut self.hour_mod_12, v % 12, 0..=11)
    }

    /// The date: from year, month and day; year and day of the year; year,
    /// week and weekday; or ISO year, week and weekday. Every other field
    /// given must agree with it.
    fn to_naive_date(&self) -> Res<Date> {
        let year = resolve_year(self.year, self.year_div_100, self.year_mod_100)?;
        let isoyear = resolve_year(self.isoyear, None, self.isoyear_mod_100)?;
        let date = if let (Some(year), Some(month), Some(day)) = (year, self.month, self.day) {
            ymd(year, month, day).ok_or(Error::OutOfRange)?
        } else if let (Some(year), Some(ordinal)) = (year, self.ordinal) {
            from_ordinal(year, ordinal).ok_or(Error::OutOfRange)?
        } else if let (Some(year), Some(week), Some(weekday)) =
            (year, self.week_from_sun, self.weekday)
        {
            // Sunday, six days after Monday, comes first in its week.
            resolve_week_date(year, week, (weekday + 1) % 7, 6)?
        } else if let (Some(year), Some(week), Some(weekday)) =
            (year, self.week_from_mon, self.weekday)
        {
            resolve_week_date(year, week, weekday, 0)?
        } else if let (Some(isoyear), Some(week), Some(weekday)) =
            (isoyear, self.isoweek, self.weekday)
        {
            iso_date(isoyear, week, weekday).ok_or(Error::OutOfRange)?
        } else {
            return Err(Error::NotEnough);
        };
        if !self.agrees_with(date) {
            return Err(Error::Impossible);
        }
        Ok(date)
    }

    /// Whether every field about the day that was given is `date`'s.
    fn agrees_with(&self, date: Date) -> bool {
        let is = |given: Option<i64>, actual: i64| given.is_none_or(|given| given == actual);
        let (year, month) = (i64::from(date.year()), i64::from(date.month()));
        let iso = date.iso_week_date();
        let isoyear = i64::from(iso.year());
        // A year before 0 has neither a century nor two last digits.
        let century = year >= 0 || (self.year_div_100, self.year_mod_100) == (None, None);
        let isocentury = isoyear >= 0 || self.isoyear_mod_100.is_none();
        is(self.year, year)
            && century
            && is(self.year_div_100, year / 100)
            && is(self.year_mod_100, year % 100)
            && is(self.quarter, (month - 1) / 3 + 1)
            && is(self.month, month)
            && is(self.day, date.day().into())
            && is(self.isoyear, isoyear)
            && isocentury
            && is(self.isoyear_mod_100, isoyear % 100)
            && is(self.isoweek, iso.week().into())
            && is(self.weekday, days_from_monday(date))
            && is(self.ordinal, date.day_of_year().into())
            && is(self.week_from_sun, weeks_from(date, 6))
            && is(self.week_from_mon, weeks_from(date, 0))
    }

    /// The time of day: hour and minute at least; seconds default to zero,
    /// a fraction needs the seconds. A leap second reads as `:59`.
    fn to_naive_time(&self) -> Res<(Time, bool)> {
        let (Some(half), Some(hour), Some(minute)) =
            (self.hour_div_12, self.hour_mod_12, self.minute)
        else {
            return Err(Error::NotEnough);
        };
        if self.nanosecond.is_some() && self.second.is_none() {
            return Err(Error::NotEnough);
        }
        let second = self.second.unwrap_or(0);
        let nano = self.nanosecond.unwrap_or(0);
        let time = hms(half * 12 + hour, minute, second.min(59), nano).ok_or(Error::OutOfRange)?;
        Ok((time, second == 60))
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
        for wrong in [Error::OutOfRange, Error::Impossible] {
            if date == Err(wrong) || time == Err(wrong) {
                return Err(wrong);
            }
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
            set_consistent(&mut parsed.second, dt.second().into())?;
        }
        set_consistent(&mut parsed.year, dt.year().into())?;
        set_consistent(&mut parsed.ordinal, dt.day_of_year().into())?;
        parsed.set_hour(dt.hour().into())?;
        set_consistent(&mut parsed.minute, dt.minute().into())?;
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
fn resolve_year(y: Option<i64>, q: Option<i64>, r: Option<i64>) -> Res<Option<i64>> {
    match (y, q, r) {
        (y, None, None) => Ok(y),
        (Some(y), q, r) => {
            let agree = y >= 0 && q.is_none_or(|q| q == y / 100) && r.is_none_or(|r| r == y % 100);
            if agree {
                Ok(Some(y))
            } else {
                Err(Error::Impossible)
            }
        }
        (None, Some(q), Some(r)) => Ok(Some(q * 100 + r)),
        (None, None, Some(r)) => Ok(Some(r + if r < 70 { 2000 } else { 1900 })),
        (None, Some(_), None) => Err(Error::NotEnough),
    }
}

/// Monday is 0, Sunday 6.
fn days_from_monday(date: Date) -> i64 {
    date.weekday().to_monday_zero_offset().into()
}

/// The number of the week holding `date`, weeks starting `start` days after
/// Monday and week 1 starting on the year's first such day.
fn weeks_from(date: Date, start: i64) -> i64 {
    (i64::from(date.day_of_year()) - (days_from_monday(date) - start).rem_euclid(7) + 6) / 7
}

/// Day `ordinal` of `year`, 1-based.
fn from_ordinal(year: i64, ordinal: i64) -> Option<Date> {
    let day = i16::try_from(ordinal).ok()?;
    ymd(year, 1, 1)?.with().day_of_year(day).build().ok()
}

fn iso_date(year: i64, week: i64, weekday: i64) -> Option<Date> {
    let weekday = Weekday::from_monday_zero_offset(i8::try_from(weekday).ok()?).ok()?;
    let (year, week) = (i16::try_from(year).ok()?, i8::try_from(week).ok()?);
    Some(ISOWeekDate::new(year, week, weekday).ok()?.date())
}

/// chrono's `resolve_week_date`: the day `offset` days into the week, weeks
/// starting `start` days after Monday.
fn resolve_week_date(year: i64, week: i64, offset: i64, start: i64) -> Res<Date> {
    let first = ymd(year, 1, 1).ok_or(Error::OutOfRange)?;
    let first_week_start = 1 + (start - days_from_monday(first)).rem_euclid(7);
    let ordinal = first_week_start + (week - 1) * 7 + offset;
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
    Some(date.to_datetime(hms(secs / 3600, secs / 60 % 60, secs % 60, 0)?))
}
