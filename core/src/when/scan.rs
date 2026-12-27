//! chrono's `format/scan.rs`: the pieces its date parsers are made of, shared
//! by the RFC 3339 parsers of [`when`](super) and the patterns of
//! `statement::strptime`. [`split_numeric`] and [`written_year`] are ours, for
//! the numeric dates of the statements and those people type.
//!
//! Each chrono scanner reads from the start of the text and returns what is
//! left with the value. The order of the checks is chrono's, so that the same
//! input fails with the same error.
use super::ParseError;

pub type Scan<'a, T> = Result<(&'a str, T), ParseError>;

/// chrono's `scan::number`: `min` to `max` ASCII digits, more are left over.
pub fn number(s: &str, min: usize, max: usize) -> Scan<'_, i64> {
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
pub fn field(s: &str, width: usize, range: std::ops::RangeInclusive<i64>) -> Scan<'_, i64> {
    in_range(number(s.trim_start(), 1, width)?, range)
}

fn in_range((s, v): (&str, i64), range: std::ops::RangeInclusive<i64>) -> Scan<'_, i64> {
    if !range.contains(&v) {
        return Err(ParseError::OutOfRange);
    }
    Ok((s, v))
}

/// Optional whitespace, then `c`.
pub fn literal(s: &str, c: char) -> Result<&str, ParseError> {
    exactly(s.trim_start(), c)
}

/// A year with an optional sign; without one, at most four digits.
pub fn year(s: &str) -> Scan<'_, i64> {
    let s = s.trim_start();
    let year = if let Some(rest) = s.strip_prefix('-') {
        let (s, v) = number(rest, 1, usize::MAX)?;
        (s, -v)
    } else if let Some(rest) = s.strip_prefix('+') {
        number(rest, 1, usize::MAX)?
    } else {
        number(s, 1, 4)?
    };
    in_range(year, i32::MIN.into()..=i32::MAX.into())
}

/// chrono's `scan::char`: exactly `c`, nothing skipped.
pub fn exactly(s: &str, c: char) -> Result<&str, ParseError> {
    match s.strip_prefix(c) {
        Some(rest) => Ok(rest),
        None if s.is_empty() => Err(ParseError::TooShort),
        None => Err(ParseError::Invalid),
    }
}

/// Exactly `width` digits, checked against `range`.
pub fn fixed(s: &str, width: usize, range: std::ops::RangeInclusive<i64>) -> Scan<'_, i64> {
    in_range(number(s, width, width)?, range)
}

/// What a fraction of that many digits is multiplied by to get nanoseconds.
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

/// `.` and one to nine digits, in nanoseconds, further digits skipped; `None`
/// if no dot.
pub fn fraction(s: &str) -> Scan<'_, Option<i64>> {
    let Some(digits) = s.strip_prefix('.') else {
        return Ok((s, None));
    };
    let (rest, v) = number(digits, 1, 9)?;
    let nano = v * SCALE[digits.len() - rest.len()];
    let rest = rest.trim_start_matches(|c: char| c.is_ascii_digit());
    Ok((rest, Some(nano)))
}

/// Exactly `digits` digits of a fraction, at most nine, in nanoseconds.
pub fn nanosecond_fixed(s: &str, digits: usize) -> Scan<'_, i64> {
    let (s, v) = number(s, digits, digits)?;
    Ok((s, v * SCALE[digits]))
}

/// chrono's `scan::colon_or_space`: any run of colons and whitespace, or none.
pub fn colon_or_space(s: &str) -> Result<&str, ParseError> {
    Ok(s.trim_start_matches(|c: char| c == ':' || c.is_whitespace()))
}

/// chrono's `scan::timezone_offset`, in seconds east of UTC: a sign (U+2212
/// MINUS SIGN too), two-digit hours, what `separator` skips and two-digit
/// minutes. `zulu` takes `Z`, `missing_minutes` takes `+HH` at the end of the
/// text. Hours go up to 99: the caller checks the range it accepts.
pub fn timezone_offset(
    s: &str,
    separator: impl FnOnce(&str) -> Result<&str, ParseError>,
    zulu: bool,
    missing_minutes: bool,
) -> Scan<'_, i32> {
    let mut chars = s.chars();
    let negative = match chars.next() {
        Some('Z' | 'z') if zulu => return Ok((chars.as_str(), 0)),
        Some('+') => false,
        Some('-' | '\u{2212}') => true,
        Some(_) => return Err(ParseError::Invalid),
        None => return Err(ParseError::TooShort),
    };
    let s = chars.as_str();
    let hours = match s.as_bytes() {
        [h1 @ b'0'..=b'9', h2 @ b'0'..=b'9', ..] => i32::from((h1 - b'0') * 10 + (h2 - b'0')),
        [_, _, ..] => return Err(ParseError::Invalid),
        _ => return Err(ParseError::TooShort),
    };
    let s = separator(&s[2..])?;
    let (s, minutes) = match s.as_bytes() {
        [m1 @ b'0'..=b'5', m2 @ b'0'..=b'9', ..] => {
            (&s[2..], i32::from((m1 - b'0') * 10 + (m2 - b'0')))
        }
        [b'6'..=b'9', b'0'..=b'9', ..] => return Err(ParseError::OutOfRange),
        [_, _, ..] => return Err(ParseError::Invalid),
        [] if missing_minutes => (s, 0),
        _ => return Err(ParseError::TooShort),
    };
    let secs = hours * 3600 + minutes * 60;
    Ok((s, if negative { -secs } else { secs }))
}

/// The `T`, `t` or space RFC 3339 has between date and time.
pub fn date_time_separator(s: &str) -> Result<&str, ParseError> {
    match s.as_bytes().first() {
        Some(b't' | b'T' | b' ') => Ok(&s[1..]),
        Some(_) => Err(ParseError::Invalid),
        None => Err(ParseError::TooShort),
    }
}

/// The fields of an RFC 3339 text, each within its own range; whether they
/// name a real date, and an offset within a day, is not checked yet.
pub struct Rfc3339 {
    pub year: i64,
    pub month: i64,
    pub day: i64,
    pub hour: i64,
    pub minute: i64,
    /// 60 for a leap second.
    pub second: i64,
    /// `None` when the text has no fraction.
    pub nano: Option<i64>,
    pub offset_secs: i32,
}

/// chrono's `parse_rfc3339_relaxed`.
pub fn rfc3339_relaxed(s: &str) -> Scan<'_, Rfc3339> {
    let (s, year) = year(s)?;
    let s = literal(s, '-')?;
    let (s, month) = field(s, 2, 1..=12)?;
    let s = literal(s, '-')?;
    let (s, day) = field(s, 2, 1..=31)?;
    let s = date_time_separator(s)?;
    let (s, hour) = field(s, 2, 0..=23)?;
    let s = literal(s, ':')?;
    let (s, minute) = field(s, 2, 0..=59)?;
    let s = literal(s, ':')?;
    let (s, second) = field(s, 2, 0..=60)?;
    let (s, nano) = fraction(s)?;
    let s = s.trim_start();
    let (s, offset_secs) = match s.as_bytes() {
        [a, b, c, ..] if [*a, *b, *c].eq_ignore_ascii_case(b"UTC") => (&s[3..], 0),
        _ => timezone_offset(s, colon_or_space, true, false)?,
    };
    let fields = Rfc3339 {
        year,
        month,
        day,
        hour,
        minute,
        second,
        nano,
        offset_secs,
    };
    Ok((s, fields))
}

/// Splits `text` on `sep`; `Some` only when every part is non-empty and
/// all-digit.
pub fn split_numeric(text: &str, sep: char) -> Option<Vec<&str>> {
    let digits = |part: &str| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit());
    text.split(sep)
        .map(|part| digits(part).then_some(part))
        .collect()
}

/// The year of a numeric date, from its all-digit text: two digits or four,
/// any other length is none. Below 100 it is in this century however it is
/// written: `24` and `0024` are both 2024, since no one keeps accounts of the
/// year 24 and spreadsheets do pad a short year with zeros.
pub fn written_year(text: &str) -> Option<i64> {
    if !matches!(text.len(), 2 | 4) {
        return None;
    }
    let year: i64 = text.parse().ok()?;
    Some(if year < 100 { 2000 + year } else { year })
}
