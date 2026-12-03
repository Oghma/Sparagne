//! Differential tests: chrono's `DateTime<FixedOffset>` and [`OffsetDateTime`]
//! must agree on every instant and offset a deterministic generator throws at
//! them, and on every string chrono's parser accepts or refuses.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::hash_map::DefaultHasher;

use chrono::{DateTime as ChronoDateTime, Datelike, FixedOffset, SecondsFormat, Timelike};

use super::*;

type Chrono = ChronoDateTime<FixedOffset>;

const SAMPLES: usize = 5_000;

/// SplitMix64: small, deterministic, good enough to spread samples.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }

    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        lo + i64::try_from(self.below(u64::try_from(hi - lo + 1).unwrap())).unwrap()
    }

    fn pick<T: Copy>(&mut self, items: &[T]) -> T {
        items[usize::try_from(self.below(items.len() as u64)).unwrap()]
    }
}

/// Seconds, non-negative nanoseconds and an offset, as chrono stores them.
fn sample(rng: &mut Rng) -> (i64, u32, i32) {
    // jiff's range less two days on each side, so that every offset fits.
    let lo = Timestamp::MIN.as_second() + 2 * 86_400;
    let hi = Timestamp::MAX.as_second() - 2 * 86_400;
    let secs = match rng.below(4) {
        0 => rng.range(lo, hi),
        1 => rng.range(-2_000_000_000, 2_000_000_000),
        2 => rng.range(-1_000_000_000, -1),
        _ => rng.range(946_684_800, 2_208_988_800),
    };
    let nanos: u32 = match rng.below(5) {
        0 => 0,
        1 => u32::try_from(rng.range(1, 999)).unwrap() * 1_000_000,
        2 => u32::try_from(rng.range(1, 999_999)).unwrap() * 1_000,
        3 => u32::try_from(rng.range(1, 999_999_999)).unwrap(),
        _ => rng.pick(&[
            500_000_000,
            250_000_000,
            123_456_000,
            123_456_789,
            1,
            999_999_999,
        ]),
    };
    let offset: i32 = match rng.below(5) {
        0 => 0,
        1 => rng.pick(&[
            3_600, 7_200, -14_400, -18_000, 19_800, 20_700, 34_200, -34_200, 45_900, 50_400,
            -43_200, -12_600,
        ]),
        2 => i32::try_from(rng.range(-1_439, 1_439)).unwrap() * 60,
        3 => i32::try_from(rng.range(-86_399, 86_399)).unwrap(),
        // Old local mean times, and seconds that round either way.
        _ => rng.pick(&[2_996, -17_762, 29, -29, 30, -30, 31, 89, 86_399, -86_399]),
    };
    (secs, nanos, offset)
}

fn chrono_of(secs: i64, nanos: u32, offset: i32) -> Chrono {
    ChronoDateTime::from_timestamp(secs, nanos)
        .unwrap()
        .with_timezone(&FixedOffset::east_opt(offset).unwrap())
}

fn ours_of(secs: i64, nanos: u32, offset: i32) -> OffsetDateTime {
    let timestamp = Timestamp::new(secs, i32::try_from(nanos).unwrap()).unwrap();
    OffsetDateTime::from_timestamp(timestamp, offset).unwrap()
}

fn subsec_nanos(value: OffsetDateTime) -> i128 {
    value.timestamp().as_nanosecond().rem_euclid(1_000_000_000)
}

fn hash_of(value: &impl Hash) -> u64 {
    let mut hasher = DefaultHasher::new();
    value.hash(&mut hasher);
    hasher.finish()
}

fn assert_same(theirs: &Chrono, ours: OffsetDateTime, input: &str) {
    assert_eq!(ours.unix_seconds(), theirs.timestamp(), "{input:?}");
    assert_eq!(
        subsec_nanos(ours),
        i128::from(theirs.nanosecond()),
        "{input:?}"
    );
    assert_eq!(
        ours.offset_seconds(),
        theirs.offset().local_minus_utc(),
        "{input:?}"
    );
}

#[test]
fn text_forms_match_chrono() {
    let mut rng = Rng(1);
    for _ in 0..SAMPLES {
        let (secs, nanos, offset) = sample(&mut rng);
        let theirs = chrono_of(secs, nanos, offset);
        let ours = ours_of(secs, nanos, offset);
        let what = format!("{secs} {nanos} {offset}");

        assert_eq!(
            serde_json::to_string(&ours).unwrap(),
            serde_json::to_string(&theirs).unwrap(),
            "{what}"
        );
        assert_eq!(ours.to_string(), theirs.to_string(), "{what}");
        assert_eq!(format!("{ours:?}"), format!("{theirs:?}"), "{what}");
        assert_eq!(ours.to_rfc3339(), theirs.to_rfc3339(), "{what}");
        for use_z in [false, true] {
            assert_eq!(
                ours.to_rfc3339_secs(use_z),
                theirs.to_rfc3339_opts(SecondsFormat::Secs, use_z),
                "{what}"
            );
        }
    }
}

#[test]
fn fields_match_chrono() {
    let mut rng = Rng(2);
    for _ in 0..SAMPLES {
        let (secs, nanos, offset) = sample(&mut rng);
        let theirs = chrono_of(secs, nanos, offset);
        let ours = ours_of(secs, nanos, offset);
        let what = format!("{secs} {nanos} {offset}");

        assert_same(&theirs, ours, &what);
        let (date, time) = (ours.local_date(), ours.local_time());
        assert_eq!(
            (
                i32::from(date.year()),
                u32::try_from(date.month()).unwrap(),
                u32::try_from(date.day()).unwrap()
            ),
            (theirs.year(), theirs.month(), theirs.day()),
            "{what}"
        );
        assert_eq!(
            (
                u32::try_from(time.hour()).unwrap(),
                u32::try_from(time.minute()).unwrap(),
                u32::try_from(time.second()).unwrap(),
                u32::try_from(time.subsec_nanosecond()).unwrap()
            ),
            (
                theirs.hour(),
                theirs.minute(),
                theirs.second(),
                theirs.nanosecond()
            ),
            "{what}"
        );
        let back = OffsetDateTime::from_local(ours.local(), offset).unwrap();
        assert_eq!(back, ours, "{what}");
        assert_eq!(back.offset_seconds(), offset, "{what}");
        if nanos == 0 {
            assert_eq!(OffsetDateTime::from_unix(secs, offset), Some(ours));
            assert_eq!(from_unix(secs), Some(ours.timestamp()));
        }
    }
}

/// Both parsers on `input`: the same value, or the same error message. chrono
/// may accept what jiff cannot hold (years past ±9999) and holds leap seconds
/// that this type moves back to `:59`.
fn check_parse(input: &str) {
    check_strict_parse(input);
    let theirs = input.parse::<Chrono>();
    let ours = input.parse::<OffsetDateTime>();
    assert_eq!(OffsetDateTime::parse_rfc3339(input), ours, "{input:?}");
    match (theirs, ours) {
        (Ok(theirs), Ok(ours)) if theirs.nanosecond() >= 1_000_000_000 => {
            assert_eq!(ours.unix_seconds(), theirs.timestamp(), "{input:?}");
            assert_eq!(
                subsec_nanos(ours),
                i128::from(theirs.nanosecond() - 1_000_000_000),
                "{input:?}"
            );
            assert_eq!(ours.local_time().second(), 59, "{input:?}");
        }
        (Ok(theirs), Ok(ours)) => {
            assert_same(&theirs, ours, input);
            assert_eq!(
                serde_json::to_string(&ours).unwrap(),
                serde_json::to_string(&theirs).unwrap(),
                "{input:?}"
            );
        }
        (Err(theirs), Err(ours)) => assert_eq!(ours.to_string(), theirs.to_string(), "{input:?}"),
        (Ok(theirs), Err(ours)) => {
            let beyond_jiff = !(-9999..=9999).contains(&theirs.year())
                || Timestamp::from_second(theirs.timestamp()).is_err()
                || OffsetDateTime::from_unix(theirs.timestamp(), 0).is_none();
            assert!(beyond_jiff, "{input:?}: chrono {theirs:?}, ours {ours}");
            assert_eq!(ours, ParseError::OutOfRange, "{input:?}");
        }
        (Err(theirs), Ok(ours)) => panic!("{input:?}: chrono {theirs}, ours {ours:?}"),
    }
}

/// chrono's `parse_from_rfc3339` and [`OffsetDateTime::parse_rfc3339_strict`]
/// accept and refuse the same strings and read the same value. Only that is
/// compared: the FFI turns every refusal into one message, and chrono checks
/// the length and the date before the time, so the error kind can differ.
fn check_strict_parse(input: &str) {
    let theirs = Chrono::parse_from_rfc3339(input);
    let ours = OffsetDateTime::parse_rfc3339_strict(input);
    match (theirs, ours) {
        (Ok(theirs), Ok(ours)) if theirs.nanosecond() >= 1_000_000_000 => {
            assert_eq!(ours.unix_seconds(), theirs.timestamp(), "{input:?}");
            assert_eq!(ours.local_time().second(), 59, "{input:?}");
        }
        (Ok(theirs), Ok(ours)) => {
            assert_same(&theirs, ours, input);
            assert_eq!(
                ours.to_rfc3339_secs(false),
                theirs.to_rfc3339_opts(SecondsFormat::Secs, false),
                "{input:?}"
            );
        }
        (Err(_), Err(_)) => {}
        (Ok(theirs), Err(ours)) => {
            let beyond_jiff = Timestamp::from_second(theirs.timestamp()).is_err()
                || OffsetDateTime::from_unix(theirs.timestamp(), 0).is_none();
            assert!(beyond_jiff, "{input:?}: chrono {theirs:?}, ours {ours}");
        }
        (Err(theirs), Ok(ours)) => panic!("{input:?}: chrono {theirs}, ours {ours:?}"),
    }
}

/// The relaxed spellings chrono accepts for the same value.
fn variants(canonical: &str) -> Vec<String> {
    let mut out = vec![
        canonical.to_owned(),
        canonical.replacen('T', "t", 1),
        canonical.replacen('T', " ", 1),
        format!("  {canonical}  "),
        format!("{canonical}\n"),
    ];
    if let Some(local) = canonical.strip_suffix('Z') {
        for zone in [
            "z", "UTC", "utc", " UTC", "+00:00", "+0000", "-00:00", " +00:00",
        ] {
            out.push(format!("{local}{zone}"));
        }
    } else {
        let (local, zone) = canonical.split_at(canonical.len() - 6);
        let (sign, hh, mm) = (&zone[..1], &zone[1..3], &zone[4..]);
        out.push(format!("{local}{sign}{hh}{mm}"));
        out.push(format!("{local}{sign}{hh} {mm}"));
        out.push(format!("{local}{sign}{hh}::{mm}"));
        out.push(format!("{local} {zone}"));
        if sign == "-" {
            out.push(format!("{local}\u{2212}{hh}:{mm}"));
        }
        // Missing minutes are an error.
        out.push(format!("{local}{sign}{hh}"));
    }
    if let Some(dot) = canonical.find('.') {
        let end = canonical[dot + 1..]
            .find(|c: char| !c.is_ascii_digit())
            .map_or(canonical.len(), |i| dot + 1 + i);
        let digits = &canonical[dot + 1..end];
        // Shorter and longer fractions, and none.
        out.push(format!("{}{}", &canonical[..dot + 2], &canonical[end..]));
        out.push(format!(
            "{}{digits}4242{}",
            &canonical[..=dot],
            &canonical[end..]
        ));
        out.push(format!("{}{}", &canonical[..dot], &canonical[end..]));
        out.push(format!("{}.{}", &canonical[..dot], &canonical[end..]));
    }
    out
}

#[test]
fn parsing_matches_chrono() {
    let mut rng = Rng(3);
    for _ in 0..SAMPLES {
        let (secs, nanos, offset) = sample(&mut rng);
        let json = serde_json::to_string(&chrono_of(secs, nanos, offset)).unwrap();
        let canonical = json.trim_matches('"');
        for input in variants(canonical) {
            check_parse(&input);
        }
        // The serde path and its round trip (offsets with seconds come back
        // rounded, the same for both; past +23:59:30 chrono cannot read back
        // what it wrote, and neither can we).
        let ours = serde_json::from_str::<OffsetDateTime>(&json);
        let theirs = serde_json::from_str::<Chrono>(&json);
        match (theirs, ours) {
            (Ok(theirs), Ok(ours)) => {
                assert_same(&theirs, ours, &json);
                assert_eq!(
                    serde_json::to_string(&ours).unwrap(),
                    serde_json::to_string(&theirs).unwrap()
                );
            }
            (Err(theirs), Err(ours)) => assert_eq!(ours.to_string(), theirs.to_string()),
            (theirs, ours) => panic!("{json}: chrono {theirs:?}, ours {ours:?}"),
        }
    }
}

#[test]
fn mangled_strings_fail_or_pass_like_chrono() {
    const ALPHABET: &[char] = &[
        '0', '1', '2', '5', '6', '9', '-', '+', ':', '.', 'T', 't', 'Z', 'z', 'U', 'C', ' ', '\t',
        'x', '\u{2212}', 'é',
    ];
    let mut rng = Rng(4);
    for _ in 0..SAMPLES {
        let (secs, nanos, offset) = sample(&mut rng);
        let canonical = chrono_of(secs, nanos, offset).to_rfc3339();
        let mut chars: Vec<char> = canonical.chars().collect();
        for _ in 0..rng.range(1, 3) {
            let at = usize::try_from(rng.below(chars.len() as u64 + 1)).unwrap();
            match rng.below(3) {
                0 if at < chars.len() => {
                    chars.remove(at);
                }
                1 if at < chars.len() => chars[at] = rng.pick(ALPHABET),
                _ => chars.insert(at, rng.pick(ALPHABET)),
            }
        }
        check_parse(&chars.into_iter().collect::<String>());
    }
}

#[test]
fn hand_picked_strings_parse_like_chrono() {
    for input in [
        "2024-03-01T10:00:00Z",
        "2024-03-01 10:00:00 UTC",
        "2024-03-01t10:00:00+0200",
        "2024-3-1T1:2:3Z",
        "24-03-01T10:00:00Z",
        "+2024-03-01T10:00:00Z",
        "-0001-03-01T10:00:00Z",
        "+10000-01-01T00:00:00Z",
        "2024 - 03 - 01T10 : 00 : 00 Z",
        "2024-03-01T10:00:00.Z",
        "2024-03-01T10:00:00 .5Z",
        "2024-03-01T10:00:00.1234567891234Z",
        "2024-02-30T10:00:00Z",
        "2023-02-29T10:00:00Z",
        "2024-13-01T10:00:00Z",
        "2024-03-01T24:00:00Z",
        "2024-03-01T10:60:00Z",
        "2024-03-01T23:59:60Z",
        "2024-03-01T23:59:60.5+01:00",
        "2024-03-01T10:00:61Z",
        "2024-03-01T10:00:00+24:00",
        "2024-03-01T10:00:00+23:59",
        "2024-03-01T10:00:00-23:59",
        "2024-03-01T10:00:00+01:60",
        "2024-03-01T10:00:00+01:6",
        "2024-03-01T10:00:00+1:00",
        "2024-03-01T10:00:00UTC+01:00",
        "2024-03-01T10:00:00ZZ",
        "2024-03-01T10:00:00",
        "2024-03-01",
        "2024-03-01T",
        "",
        "   ",
        "99999999999999999999-01-01T00:00:00Z",
        "-9999-01-01T00:00:00+23:00",
        "9999-12-31T23:59:59-23:00",
        "2024-03-01\u{2212}10:00:00Z",
        // What only the strict parser refuses, or only it accepts.
        "2024-03-01T10:00:00+02",
        "2024-03-01T10:00:00+0200",
        "2024-03-01T10:00:00+02::00",
        "2024-03-01T10:00:00 +02:00",
        " 2024-03-01T10:00:00Z",
        "2024-03-01T10:00:00Z ",
        "2024-03-01 10:00:00z",
        "2024-03-01t10:00:00-00:00",
        "2024-03-01T10:00:00\u{2212}02:00",
        "2024-03-01T10:00:00+99:00",
        "2024-03-01T10:00:00.5",
        "0000-01-01T00:00:00Z",
        "9999-12-31T23:59:59.999999999+23:59",
    ] {
        check_parse(input);
    }
}

#[test]
fn equality_ordering_and_hash_follow_the_instant() {
    let mut rng = Rng(5);
    for _ in 0..SAMPLES {
        let a = sample(&mut rng);
        let mut b = sample(&mut rng);
        if rng.below(2) == 0 {
            // The same instant written with another offset.
            b = (a.0, a.1, b.2);
        }
        let (ca, cb) = (chrono_of(a.0, a.1, a.2), chrono_of(b.0, b.1, b.2));
        let (oa, ob) = (ours_of(a.0, a.1, a.2), ours_of(b.0, b.1, b.2));
        assert_eq!(oa.cmp(&ob), ca.cmp(&cb), "{a:?} {b:?}");
        assert_eq!(oa.partial_cmp(&ob), ca.partial_cmp(&cb), "{a:?} {b:?}");
        assert_eq!(oa == ob, ca == cb, "{a:?} {b:?}");
        if oa == ob {
            assert_eq!(hash_of(&oa), hash_of(&ob), "{a:?} {b:?}");
        }
    }
}

#[test]
fn offsets_outside_a_day_are_refused_like_chrono() {
    for offset in [
        -86_401,
        -86_400,
        -86_399,
        -1,
        0,
        1,
        86_399,
        86_400,
        86_401,
        i32::MIN,
    ] {
        assert_eq!(
            OffsetDateTime::from_unix(0, offset).is_some(),
            FixedOffset::east_opt(offset).is_some(),
            "{offset}"
        );
    }
    assert!(OffsetDateTime::from_unix(i64::MAX, 0).is_none());
    assert_eq!(from_unix(i64::MIN), None);
}

#[test]
fn unix_seconds_round_down_before_1970() {
    let half_before = Timestamp::new(-1, -500_000_000).unwrap();
    assert_eq!(half_before.as_second(), -1);
    assert_eq!(unix_seconds(half_before), -2);
    assert_eq!(
        unix_seconds(half_before),
        ChronoDateTime::from_timestamp(-2, 500_000_000)
            .unwrap()
            .timestamp()
    );
    let ours = OffsetDateTime::from_timestamp(half_before, 3_600).unwrap();
    assert_eq!(ours.unix_seconds(), -2);
    assert_eq!(ours.to_rfc3339_secs(true), "1970-01-01T00:59:58+01:00");
}

#[test]
fn known_examples() {
    let cases = [
        ("2024-03-01T10:00:00Z", "2024-03-01 10:00:00 +00:00"),
        (
            "2024-03-01T10:00:00.250+02:00",
            "2024-03-01 10:00:00.250 +02:00",
        ),
        (
            "2024-03-01T10:00:00.123456-04:00",
            "2024-03-01 10:00:00.123456 -04:00",
        ),
        (
            "1969-12-31T23:59:59.500000001+05:30",
            "1969-12-31 23:59:59.500000001 +05:30",
        ),
        ("0001-01-01T00:00:00Z", "0001-01-01 00:00:00 +00:00"),
    ];
    for (json, display) in cases {
        let value: OffsetDateTime = json.parse().unwrap();
        assert_eq!(
            serde_json::to_string(&value).unwrap(),
            format!("\"{json}\"")
        );
        assert_eq!(value.to_string(), display);
    }
    // Rome's local mean time: exact in Display, rounded to minutes in RFC 3339.
    let lmt = OffsetDateTime::from_unix(-2_840_140_800, 2_996).unwrap();
    assert_eq!(lmt.to_string(), "1880-01-01 00:49:56 +00:49:56");
    assert_eq!(
        serde_json::to_string(&lmt).unwrap(),
        "\"1880-01-01T00:49:56+00:50\""
    );
    assert_eq!(lmt.to_rfc3339_secs(false), "1880-01-01T00:49:56+00:50");
    // A zero offset is `Z` only when asked for.
    let utc = OffsetDateTime::from_unix(0, 0).unwrap();
    assert_eq!(utc.to_rfc3339_secs(false), "1970-01-01T00:00:00+00:00");
    assert_eq!(utc.to_rfc3339_secs(true), "1970-01-01T00:00:00Z");
    assert_eq!(utc.local(), jiff::civil::date(1970, 1, 1).at(0, 0, 0, 0));
}

// ---- calendar dates --------------------------------------------------------

/// A date in jiff's calendar, mostly near today, sometimes at the far ends.
fn sample_date(rng: &mut Rng) -> chrono::NaiveDate {
    let year = match rng.below(4) {
        0 => rng.range(-9999, 9999),
        1 => rng.range(0, 99),
        2 => rng.pick(&[-9999, -1, 0, 1, 1969, 1970, 2024, 9999]),
        _ => rng.range(1900, 2100),
    };
    let year = i32::try_from(year).unwrap();
    let month = u32::try_from(rng.range(1, 12)).unwrap();
    let day = u32::try_from(rng.range(1, 31)).unwrap();
    (1..=day)
        .rev()
        .find_map(|d| chrono::NaiveDate::from_ymd_opt(year, month, d))
        .unwrap()
}

fn jiff_of(date: chrono::NaiveDate) -> Date {
    ymd(
        i64::from(date.year()),
        i64::from(date.month()),
        i64::from(date.day()),
    )
    .unwrap()
}

/// Whether two parse results agree; beyond jiff's calendar is the one place
/// chrono may accept alone.
fn same_date<E: fmt::Debug>(
    input: &str,
    theirs: Result<chrono::NaiveDate, E>,
    ours: Result<Date, ParseError>,
) {
    match (&theirs, &ours) {
        (Ok(t), Ok(o)) => assert_eq!(jiff_of(*t), *o, "{input:?}"),
        (Err(_), Err(_)) => {}
        (Ok(t), Err(ParseError::OutOfRange)) if !(-9999..=9999).contains(&t.year()) => {}
        _ => panic!("{input:?}: chrono {theirs:?}, ours {ours:?}"),
    }
}

/// Both date parsers take or refuse `input` as chrono does, with the same day.
fn check_date_parse(input: &str) {
    same_date(input, input.parse::<chrono::NaiveDate>(), parse_date(input));
    same_date(
        input,
        chrono::NaiveDate::parse_from_str(input, "%Y-%m-%d"),
        parse_date_ymd(input),
    );
}

#[derive(Serialize)]
struct Wrapped(#[serde(with = "super::serde_date")] Date);

#[test]
fn dates_read_and_write_like_chrono() {
    const ALPHABET: &[char] = &['0', '1', '2', '9', '-', '+', ' ', '\t', 'T', 'x', 'é'];
    let mut rng = Rng(11);
    for _ in 0..SAMPLES {
        let theirs = sample_date(&mut rng);
        let ours = jiff_of(theirs);
        let text = theirs.to_string();
        assert_eq!(date_text(ours), text);
        assert_eq!(date_text(ours), theirs.format("%Y-%m-%d").to_string());
        assert_eq!(
            serde_json::to_string(&Wrapped(ours)).unwrap(),
            serde_json::to_string(&theirs).unwrap()
        );
        assert_eq!(parse_date(&text), Ok(ours));
        assert_eq!(parse_date_ymd(&text), Ok(ours));
        check_date_parse(&text);
        check_date_parse(&format!(" {text} "));
        check_date_parse(&text.replace("-0", "-"));
        check_date_parse(&format!("+{text}"));
        let mut chars: Vec<char> = text.chars().collect();
        for _ in 0..rng.range(1, 3) {
            let at = usize::try_from(rng.below(chars.len() as u64 + 1)).unwrap();
            match rng.below(3) {
                0 if at < chars.len() => {
                    chars.remove(at);
                }
                1 if at < chars.len() => chars[at] = rng.pick(ALPHABET),
                _ => chars.insert(at, rng.pick(ALPHABET)),
            }
        }
        check_date_parse(&chars.into_iter().collect::<String>());
    }
    for input in [
        "",
        "2026",
        "2026-",
        "2026-09",
        "2026-09-",
        "2026-9-1",
        "2026 - 9 - 1",
        "2026- 9- 1",
        "2026 -09-01",
        "+2026-09-01",
        "-0001-01-01",
        "+002026-09-01",
        "02026-09-01",
        "20260901",
        "2026-09-01T10:00",
        "2026-02-29",
        "2024-02-29",
        "2026-13-01",
        "2026-00-01",
        "2026-09-32",
        "+10000-01-01",
        "-10000-01-01",
        "2026-09-01x",
        "9999999999999999999-01-01",
    ] {
        check_date_parse(input);
    }
}

#[test]
fn optional_dates_read_null_and_missing_as_none() {
    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct Holder {
        #[serde(default, with = "super::serde_date::option")]
        day: Option<Date>,
    }
    let some = Holder {
        day: Some(jiff::civil::date(-1, 3, 4)),
    };
    let json = serde_json::to_string(&some).unwrap();
    assert_eq!(json, r#"{"day":"-0001-03-04"}"#);
    assert_eq!(serde_json::from_str::<Holder>(&json).unwrap(), some);
    assert_eq!(
        serde_json::to_string(&Holder { day: None }).unwrap(),
        r#"{"day":null}"#
    );
    for json in [r#"{"day":null}"#, "{}"] {
        assert_eq!(
            serde_json::from_str::<Holder>(json).unwrap(),
            Holder { day: None }
        );
    }
    assert!(serde_json::from_str::<Holder>(r#"{"day":"2026-02-30"}"#).is_err());
    assert!(serde_json::from_str::<Holder>(r#"{"day":20260901}"#).is_err());
}

#[test]
fn day_arithmetic_matches_chrono() {
    let mut rng = Rng(12);
    for _ in 0..SAMPLES {
        let (a, b) = (sample_date(&mut rng), sample_date(&mut rng));
        assert_eq!(days_between(jiff_of(a), jiff_of(b)), (b - a).num_days());
        let n = rng.range(-1_000_000, 1_000_000);
        let theirs = a
            .checked_add_signed(chrono::TimeDelta::try_days(n).unwrap())
            .filter(|d| (-9999..=9999).contains(&d.year()));
        assert_eq!(add_days(jiff_of(a), n), theirs.map(jiff_of), "{a} + {n}");
    }
}
