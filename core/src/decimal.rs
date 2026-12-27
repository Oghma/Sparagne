//! Exact decimals: how many coins or shares, and what one of them costs.
//! Never a float, so a quantity reads back as it was typed and every device
//! works out the same value.

use serde::{Deserialize, Deserializer, Serialize, Serializer, de};

use crate::{DomainError, Result};

/// The digits kept after the point, and at most before it.
const DIGITS: usize = 12;
/// One, in units.
const ONE: i128 = 10_i128.pow(12);

/// A number `>= 0` with at most twelve digits before the point and twelve
/// after it. Written as text (`"0.25"`), with no needless zeros, in the log,
/// in the database and across the FFI.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ExactDecimal(i128);

impl ExactDecimal {
    /// Reads `digits[.digits]`: no sign, no grouping, no exponent, never
    /// rounded.
    pub fn parse(text: &str) -> Result<Self> {
        let refused = || DomainError::InvalidAmount(format!("invalid decimal: '{text}'"));
        let (whole, fraction) = text.split_once('.').unwrap_or((text, "0"));
        let digits = |part: &str| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit());
        let whole = whole.trim_start_matches('0');
        let fraction_kept = fraction.trim_end_matches('0');
        if !digits(fraction)
            || !text.starts_with(|c: char| c.is_ascii_digit())
            || whole.len() > DIGITS
            || fraction_kept.len() > DIGITS
        {
            return Err(refused());
        }
        format!("0{whole}{fraction_kept:0<DIGITS$}")
            .parse()
            .map(Self)
            .map_err(|_| refused())
    }

    /// `self` things at `price` each, in cents, half a cent rounded up;
    /// `None` when it does not fit.
    #[must_use]
    pub fn cents_at(self, price: Self) -> Option<i64> {
        let cent = ONE * ONE / 100;
        let product = self.0.checked_mul(price.0)?;
        i64::try_from((product + cent / 2) / cent).ok()
    }
}

impl std::fmt::Display for ExactDecimal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let text = format!("{}.{:0>DIGITS$}", self.0 / ONE, self.0 % ONE);
        f.write_str(text.trim_end_matches('0').trim_end_matches('.'))
    }
}

impl Serialize for ExactDecimal {
    fn serialize<S: Serializer>(&self, serializer: S) -> std::result::Result<S::Ok, S::Error> {
        serializer.collect_str(self)
    }
}

impl<'de> Deserialize<'de> for ExactDecimal {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> std::result::Result<Self, D::Error> {
        let text = String::deserialize(deserializer)?;
        Self::parse(&text).map_err(de::Error::custom)
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    fn decimal(text: &str) -> ExactDecimal {
        ExactDecimal::parse(text).unwrap()
    }

    #[test]
    fn a_decimal_reads_back_as_typed_without_needless_zeros() {
        for (text, written) in [
            ("0", "0"),
            ("0.0", "0"),
            ("0.12345678", "0.12345678"),
            ("0.000000000001", "0.000000000001"),
            ("007.50", "7.5"),
            ("100", "100"),
            ("999999999999.999999999999", "999999999999.999999999999"),
            ("1.0000000000000", "1"),
        ] {
            assert_eq!(decimal(text).to_string(), written, "{text}");
            assert_eq!(decimal(written), decimal(text), "{text}");
        }
    }

    #[test]
    fn anything_else_is_refused() {
        for text in [
            "",
            ".",
            ".5",
            "5.",
            "-1",
            "+1",
            "1,5",
            "1e3",
            " 1",
            "1 ",
            "1.2.3",
            "abc",
            "a1",
            "é.1",
            "1000000000000",
            "0.0000000000001",
        ] {
            assert!(ExactDecimal::parse(text).is_err(), "{text}");
        }
    }

    #[test]
    fn a_value_rounds_half_a_cent_up_and_says_when_it_does_not_fit() {
        let cents = |quantity, price| decimal(quantity).cents_at(decimal(price));
        assert_eq!(cents("0.25", "60000"), Some(1_500_000));
        assert_eq!(cents("0.12345678", "81234.56"), Some(1_002_896));
        assert_eq!(cents("1", "0.005"), Some(1));
        assert_eq!(cents("1", "0.004999999999"), Some(0));
        assert_eq!(cents("1000000000", "0.00000834"), Some(834_000));
        assert_eq!(cents("0", "5"), Some(0));
        assert_eq!(cents("999999999999", "999999999999"), None);
    }
}
