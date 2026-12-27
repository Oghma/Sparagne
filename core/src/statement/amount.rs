//! Exact decimal amounts, read from the text and never through a float.
//!
//! Unlike [`crate::parse_major`], which refuses what it cannot hold,
//! a statement amount with more decimals than the currency is rounded half
//! away from zero: card exports write top-ups with a dozen decimals.

use crate::money::grouped_in_thousands;

/// An amount of the statement in minor units.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Amount {
    /// Signed as the file wrote it; from two columns, negative for money out
    /// ([`parse_split`]).
    pub minor: i64,
    /// The decimals past the currency's changed the value.
    pub rounded: bool,
}

/// What banks put between thousands besides the mark that is not the decimal
/// one: an apostrophe or a space, straight or typographic, plain or not.
const THOUSANDS_MARKS: [char; 6] = ['\'', '\u{2019}', ' ', '\u{a0}', '\u{2009}', '\u{202f}'];

/// Parses `[+|-] digits [ sep digits ]`, where `sep` is `,` when
/// `decimal_comma` and `.` otherwise. `minor_units` is the number of decimals
/// the currency keeps.
///
/// The digits before `sep` may have their thousands apart, all by the same
/// mark: the other of `,` and `.`, or one of [`THOUSANDS_MARKS`]. Only whole
/// groups of three after a first one of one to three are thousands
/// (`1.850,00`), so any other place of a mark is refused, never guessed; so is
/// a number starting with 0 (`0.850`), which is a decimal under the wrong
/// mark. The decimal mark is told and not guessed here, which leaves
/// `1.850` with a decimal comma one reading, 1850, as when it is typed
/// ([`crate::money::parse_typed`]).
pub(super) fn parse_amount(
    text: &str,
    decimal_comma: bool,
    minor_units: u8,
) -> Result<Amount, String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Err("the amount is empty".to_string());
    }
    // U+2212 is the minus sign some spreadsheets write instead of a hyphen.
    let negative = trimmed.starts_with(['-', '\u{2212}']);
    let rest = trimmed
        .strip_prefix(['-', '\u{2212}', '+'])
        .unwrap_or(trimmed)
        .trim_start();
    let (separator, other) = if decimal_comma {
        (',', '.')
    } else {
        ('.', ',')
    };
    let (whole, fraction) = rest.split_once(separator).unwrap_or((rest, ""));
    let whole = match whole
        .chars()
        .find(|c| *c == other || THOUSANDS_MARKS.contains(c))
    {
        Some(mark) if !whole.starts_with('0') && grouped_in_thousands(whole, mark) => {
            whole.replace(mark, "")
        }
        _ => whole.to_string(),
    };
    let digits = |s: &str| s.bytes().all(|b| b.is_ascii_digit());
    if (whole.is_empty() && fraction.is_empty()) || !digits(&whole) || !digits(fraction) {
        return Err(if rest.contains(other) {
            format!(
                "'{trimmed}' has a '{other}' that does not separate thousands: \
                 the decimal mark is '{separator}'"
            )
        } else {
            format!("'{trimmed}' is not an amount")
        });
    }

    let too_large = || format!("'{trimmed}' is too large");
    let keep = usize::from(minor_units);
    let (kept, dropped) = fraction.split_at(fraction.len().min(keep));
    let mut magnitude: i64 = format!("0{whole}{kept:0<keep$}")
        .parse()
        .map_err(|_| too_large())?;
    if dropped.bytes().next().is_some_and(|b| b >= b'5') {
        magnitude = magnitude.checked_add(1).ok_or_else(too_large)?;
    }
    Ok(Amount {
        minor: if negative { -magnitude } else { magnitude },
        rounded: dropped.bytes().any(|b| b != b'0'),
    })
}

/// The amount of a row whose money out (`debit`) and money in (`credit`) are
/// in two cells, negative when it goes out. One cell holds it and the other
/// is empty or zero. Banks print money out both as `12.00` and as `-12.00`;
/// money in with a minus could mean either way, so it is refused.
pub(super) fn parse_split(
    debit: &str,
    credit: &str,
    decimal_comma: bool,
    minor_units: u8,
) -> Result<Amount, String> {
    let read = |text: &str| {
        (!text.trim().is_empty())
            .then(|| parse_amount(text, decimal_comma, minor_units))
            .transpose()
    };
    let (out, into) = (read(debit)?, read(credit)?);
    let moves = |amount: &Amount| amount.minor != 0;
    match (out.filter(moves), into.filter(moves)) {
        (Some(_), Some(_)) => Err(format!(
            "money out '{}' and money in '{}' are both filled in",
            debit.trim(),
            credit.trim()
        )),
        (Some(out), None) => Ok(Amount {
            minor: -out.minor.abs(),
            ..out
        }),
        (None, Some(into)) if into.minor < 0 => {
            Err(format!("money in '{}' is negative", credit.trim()))
        }
        (None, Some(into)) => Ok(into),
        (None, None) => out
            .or(into)
            .ok_or_else(|| "money out and money in are both empty".to_string()),
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    fn eur(text: &str) -> (i64, bool) {
        let amount = parse_amount(text, false, 2).unwrap();
        (amount.minor, amount.rounded)
    }

    #[test]
    fn exact_amounts_keep_their_sign() {
        assert_eq!(eur("12.34"), (1234, false));
        assert_eq!(eur("-24.99"), (-2499, false));
        assert_eq!(eur("+3"), (300, false));
        assert_eq!(eur(" 7.5 "), (750, false));
        assert_eq!(eur("- 0.01"), (-1, false));
        assert_eq!(eur("\u{2212}4.20"), (-420, false));
        assert_eq!(eur(".5"), (50, false));
        assert_eq!(eur("0"), (0, false));
    }

    #[test]
    fn extra_decimals_round_half_away_from_zero() {
        assert_eq!(eur("126.017164395008"), (12602, true));
        assert_eq!(eur("0.005"), (1, true));
        assert_eq!(eur("-0.005"), (-1, true));
        assert_eq!(eur("0.00499"), (0, true));
        assert_eq!(eur("-2.994999"), (-299, true));
        assert_eq!(eur("9.999"), (1000, true));
    }

    #[test]
    fn trailing_zeros_are_not_rounding() {
        assert_eq!(eur("12.500"), (1250, false));
        assert_eq!(eur("3.000000000000"), (300, false));
    }

    #[test]
    fn the_decimal_comma_swaps_the_separators() {
        let amount = parse_amount("-1850,5", true, 2).unwrap();
        assert_eq!(amount.minor, -185_050);
        assert!(parse_amount("12,50", false, 2).is_err());
        assert!(parse_amount("12.50", true, 2).is_err());
    }

    #[test]
    fn thousands_may_be_apart() {
        for (text, minor) in [
            ("1.850,00", 185_000),
            ("-1.850,5", -185_050),
            ("12.345.678,90", 1_234_567_890),
            // Without decimals it is what `parse_typed` reads.
            ("1.850", 185_000),
            ("999.999", 99_999_900),
            ("1'850,00", 185_000),
            ("1\u{2019}850,00", 185_000),
            ("1 850,00", 185_000),
            ("- 1\u{a0}850,00", -185_000),
            ("12\u{202f}345\u{202f}678,90", 1_234_567_890),
        ] {
            let read = |text: &str, comma| parse_amount(text, comma, 2).map(|a| a.minor);
            assert_eq!(read(text, true), Ok(minor), "{text:?}");
            // The same with the marks swapped.
            let swapped: String = text
                .chars()
                .map(|c| match c {
                    ',' => '.',
                    '.' => ',',
                    c => c,
                })
                .collect();
            assert_eq!(read(&swapped, false), Ok(minor), "{swapped:?}");
        }
        assert_eq!(eur("1,850.004"), (185_000, true));
        // The decimal mark never separates thousands.
        assert_eq!(eur("1.850"), (185, false));
    }

    #[test]
    fn a_mark_out_of_place_is_refused() {
        for text in [
            "1.85,00",
            "1.8500",
            "1.8500,00",
            "1850.000,00",
            ".850",
            ".850,00",
            "1..850,00",
            "1.850.,00",
            "1.850,00.",
            "1,850.00",
            "0.850",
            "012.345,00",
            "1.234 567,00",
            "1.234.56,00",
        ] {
            let error = parse_amount(text, true, 2).unwrap_err();
            assert_eq!(
                error,
                format!(
                    "'{text}' has a '.' that does not separate thousands: \
                     the decimal mark is ','"
                )
            );
        }
        for text in ["1 85,00", "1'8500,00", "1  850,00", "1 234'567,00"] {
            assert_eq!(
                parse_amount(text, true, 2).unwrap_err(),
                format!("'{text}' is not an amount")
            );
        }
    }

    #[test]
    fn two_cells_make_one_amount_negative_when_it_goes_out() {
        let split = |debit, credit| parse_split(debit, credit, true, 2).map(|a| a.minor);
        assert_eq!(split("12,00", ""), Ok(-1200));
        assert_eq!(split("-12,00", " "), Ok(-1200));
        assert_eq!(split("", "12,00"), Ok(1200));
        assert_eq!(split("0,00", "+12,00"), Ok(1200));
        assert_eq!(split("12,00", "0,00"), Ok(-1200));
        assert_eq!(split("0,00", ""), Ok(0));
        assert_eq!(split("0,00", "0,00"), Ok(0));
        assert_eq!(split("1.200,00", ""), Ok(-120_000));
        assert_eq!(split("", "12.000,00"), Ok(1_200_000));
        for (debit, credit) in [
            ("", ""),
            ("12,00", "3,00"),
            ("", "-12,00"),
            ("12,00", "n/a"),
            ("1.20,00", ""),
        ] {
            assert!(split(debit, credit).is_err(), "{debit:?} {credit:?}");
        }
    }

    #[test]
    fn currencies_without_decimals_round_to_units() {
        let amount = parse_amount("1234.5", false, 0).unwrap();
        assert_eq!((amount.minor, amount.rounded), (1235, true));
    }
}
