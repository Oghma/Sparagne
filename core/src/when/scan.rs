//! chrono's `format/scan.rs`: the pieces its date parsers are made of, shared
//! by the RFC 3339 parsers of [`when`](super) and the patterns of
//! `statement::strptime`.
//!
//! Each scanner reads from the start of the text and returns what is left with
//! the value. The order of the checks is chrono's, so that the same input
//! fails with the same error.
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
    let (s, v) = number(s.trim_start(), 1, width)?;
    if !range.contains(&v) {
        return Err(ParseError::OutOfRange);
    }
    Ok((s, v))
}

/// Optional whitespace, then `c`.
pub fn literal(s: &str, c: char) -> Result<&str, ParseError> {
    let s = s.trim_start();
    match s.strip_prefix(c) {
        Some(rest) => Ok(rest),
        None if s.is_empty() => Err(ParseError::TooShort),
        None => Err(ParseError::Invalid),
    }
}

/// A year with an optional sign; without one, at most four digits.
pub fn year(s: &str) -> Scan<'_, i64> {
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
    let (s, v) = number(s, width, width)?;
    if !range.contains(&v) {
        return Err(ParseError::OutOfRange);
    }
    Ok((s, v))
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
