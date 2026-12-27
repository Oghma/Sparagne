//! Money parsing (integer minor units).

use crate::{Currency, DomainError, Result};

/// Parses `[+|-] digits [ (.|,) up to minor_units digits ]` into signed
/// integer minor units, positive an increase.
///
/// No thousands separators, no symbols, no leading separator. More
/// fraction digits than the currency allows is an error, never rounded.
pub(crate) fn parse_major(input: &str, currency: Currency) -> Result<i64> {
    let empty = || DomainError::InvalidAmount("empty amount".to_string());
    let invalid = || DomainError::InvalidAmount("invalid amount".to_string());
    let overflow = || DomainError::InvalidAmount("amount too large".to_string());

    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err(empty());
    }
    let (is_negative, rest) = if let Some(s) = trimmed.strip_prefix('-') {
        (true, s)
    } else if let Some(s) = trimmed.strip_prefix('+') {
        (false, s)
    } else {
        (false, trimmed)
    };
    let rest = rest.trim();
    if rest.is_empty() {
        return Err(empty());
    }
    let rest = rest.replace(',', ".");
    let mut parts = rest.split('.');
    let major_str = parts.next().ok_or_else(invalid)?;
    let frac_str = parts.next();
    if parts.next().is_some() {
        return Err(invalid());
    }
    if major_str.is_empty() || !major_str.chars().all(|c| c.is_ascii_digit()) {
        return Err(invalid());
    }
    let major: i64 = major_str.parse().map_err(|_| invalid())?;

    let allowed = usize::from(currency.minor_units());
    let frac_raw = frac_str.unwrap_or("");
    if !frac_raw.chars().all(|c| c.is_ascii_digit()) {
        return Err(invalid());
    }
    if frac_raw.len() > allowed {
        return Err(DomainError::InvalidAmount("too many decimals".to_string()));
    }
    let scale: i64 = 10i64.pow(u32::from(currency.minor_units()));
    let frac_val: i64 = if frac_raw.is_empty() {
        0
    } else {
        let padded = format!("{frac_raw:0<width$}", width = allowed);
        padded.parse().map_err(|_| invalid())?
    };
    let total = major
        .checked_mul(scale)
        .and_then(|v| v.checked_add(frac_val))
        .ok_or_else(overflow)?;
    if is_negative {
        total.checked_neg().ok_or_else(overflow)
    } else {
        Ok(total)
    }
}

/// [`parse_major`] on an amount as a person types it, which may group its
/// thousands with dots the way the app writes them (`2.448,53`).
///
/// With a comma, the dots before it are thousands separators. Without one,
/// dots that each start a group of exactly three digits (`1.400`,
/// `12.500.000`) are thousands too, and any other dot is the decimal point
/// (`12.50`). The two never meet: an amount has at most two decimals. This is
/// the rule of the app's `MoneyInput`, so a figure reads the same in the
/// quick-add line and in every other field.
pub(crate) fn parse_typed(input: &str, currency: Currency) -> Result<i64> {
    let trimmed = input.trim();
    match trimmed.rsplit_once(',') {
        Some((major, fraction)) => {
            parse_major(&format!("{},{fraction}", major.replace('.', "")), currency)
        }
        None if grouped_in_thousands(trimmed) => parse_major(&trimmed.replace('.', ""), currency),
        None => parse_major(trimmed, currency),
    }
}

/// `1.400`, `12.500.000`, with a sign or not: one to three digits, then one
/// or more dots each followed by exactly three.
fn grouped_in_thousands(text: &str) -> bool {
    let digits = |group: &str| group.bytes().all(|b| b.is_ascii_digit());
    let unsigned = text.strip_prefix(['-', '+']).unwrap_or(text);
    let Some((first, rest)) = unsigned.split_once('.') else {
        return false;
    };
    (1..=3).contains(&first.len())
        && digits(first)
        && rest
            .split('.')
            .all(|group| group.len() == 3 && digits(group))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    #[test]
    fn parse_accepts_dot_or_comma_and_sign() {
        let p = |s| parse_major(s, Currency::Eur).unwrap();
        assert_eq!(p("10"), 1000);
        assert_eq!(p("10.5"), 1050);
        assert_eq!(p("10,50"), 1050);
        assert_eq!(p("-0.01"), -1);
        assert_eq!(p("+1.00"), 100);
        assert_eq!(p("  2.30 "), 230);
    }

    #[test]
    fn parse_rejects_bad_input() {
        for s in [
            "12.345", "0.001", ".5", "1.000,50", "1,000.50", "abc", "", "+-5",
        ] {
            assert!(parse_major(s, Currency::Eur).is_err(), "{s}");
        }
    }

    #[test]
    fn typed_amounts_may_group_thousands_with_dots() {
        for (text, minor) in [
            ("12.50", 1_250),
            ("12,50", 1_250),
            ("12.5", 1_250),
            ("4250.5", 425_050),
            ("1.40", 140),
            ("1.400", 140_000),
            ("-1.400", -140_000),
            ("+1.400", 140_000),
            ("12.500.000", 1_250_000_000),
            ("2.448,53", 244_853),
            ("4.250,00", 425_000),
            ("1.234.567,89", 123_456_789),
            ("0", 0),
        ] {
            assert_eq!(parse_typed(text, Currency::Eur), Ok(minor), "{text}");
        }
    }

    #[test]
    fn typed_amounts_refuse_any_other_grouping() {
        for text in [
            "1,234",
            "10,000",
            "1,234.56",
            "1,234,567",
            "1.234,567",
            "1234.567",
            "1.4000",
            "1.400.5",
            "1..400",
            ".400",
            "1.400.",
            ".",
            ",",
            "1.40a",
            "",
        ] {
            assert!(parse_typed(text, Currency::Eur).is_err(), "{text}");
        }
    }
}
