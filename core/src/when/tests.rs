//! chrono's behaviour, pinned. The files under `golden/` hold what chrono
//! 0.4.45 (`DateTime<FixedOffset>`, `NaiveDate`) wrote, read and refused for
//! the inputs a deterministic generator makes, one line per input; these tests
//! make the same inputs, write the same lines from [`OffsetDateTime`] and the
//! date helpers, and compare. Each file lists its first lines in full and ends
//! its header with an FNV-1a digest of every line, so all the samples are
//! still compared, not only the listed ones. The files cannot be rewritten
//! now that chrono is gone: the writer, `when/tests/generate.rs`, is in the
//! git history.
//!
//! Where this type cannot follow chrono the files already say what it does
//! instead: a value beyond jiff's range is `err input is out of range` (`err`
//! for the strict parser, `range` for a date), and a leap second is written as
//! chrono writes the same fraction one second earlier.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::hash_map::DefaultHasher;

use super::*;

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

/// A date in jiff's calendar, mostly near today, sometimes at the far ends.
fn sample_date(rng: &mut Rng) -> Date {
    let year = match rng.below(4) {
        0 => rng.range(-9999, 9999),
        1 => rng.range(0, 99),
        2 => rng.pick(&[-9999, -1, 0, 1, 1969, 1970, 2024, 9999]),
        _ => rng.range(1900, 2100),
    };
    let year = i16::try_from(year).unwrap();
    let month = i8::try_from(rng.range(1, 12)).unwrap();
    let day = i8::try_from(rng.range(1, 31)).unwrap();
    (1..=day)
        .rev()
        .find_map(|d| Date::new(year, month, d).ok())
        .unwrap()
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

/// One to three random deletions, replacements or insertions from `alphabet`.
fn mangle(rng: &mut Rng, text: &str, alphabet: &[char]) -> String {
    let mut chars: Vec<char> = text.chars().collect();
    for _ in 0..rng.range(1, 3) {
        let at = usize::try_from(rng.below(chars.len() as u64 + 1)).unwrap();
        match rng.below(3) {
            0 if at < chars.len() => {
                chars.remove(at);
            }
            1 if at < chars.len() => chars[at] = rng.pick(alphabet),
            _ => chars.insert(at, rng.pick(alphabet)),
        }
    }
    chars.into_iter().collect()
}

const DATE_TIME_ALPHABET: &[char] = &[
    '0', '1', '2', '5', '6', '9', '-', '+', ':', '.', 'T', 't', 'Z', 'z', 'U', 'C', ' ', '\t', 'x',
    '\u{2212}', 'é',
];

const DATE_ALPHABET: &[char] = &['0', '1', '2', '9', '-', '+', ' ', '\t', 'T', 'x', 'é'];

/// Inputs for the date-time parsers that no generator makes.
const HAND_PICKED: &[&str] = &[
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
];

/// Inputs for the date parsers that no generator makes.
const HAND_PICKED_DATES: &[&str] = &[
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
];

// ---- the golden files --------------------------------------------------------

/// FNV-1a over the lines, each followed by a newline.
fn digest(lines: &[String]) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in lines.iter().flat_map(|l| l.bytes().chain(*b"\n")) {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}

/// The first line after the comments: how many lines there are, and their digest.
fn header(lines: &[String]) -> String {
    format!("lines {} fnv1a64 {:016x}", lines.len(), digest(lines))
}

/// `lines` against a golden file: the listed lines one by one, then the count
/// and digest of all of them.
fn check_golden(golden: &str, lines: &[String]) {
    let mut rows = golden.lines().filter(|l| !l.starts_with('#'));
    let expected_header = rows.next().expect("a header line");
    let mut listed = 0;
    for (i, (want, got)) in rows.zip(lines).enumerate() {
        assert_eq!(got, want, "line {} of the listed samples", i + 1);
        listed += 1;
    }
    assert!(listed > 0, "no listed samples");
    assert_eq!(
        header(lines),
        expected_header,
        "a sample past the {listed} listed ones no longer gives chrono's line"
    );
}

// ---- lines, as the golden files write them -----------------------------------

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

fn json(value: OffsetDateTime) -> String {
    serde_json::to_string(&value).unwrap()
}

/// Unix seconds, subsecond nanoseconds and offset.
fn value_text(value: OffsetDateTime) -> String {
    format!(
        "{} {} {}",
        value.unix_seconds(),
        subsec_nanos(value),
        value.offset_seconds()
    )
}

/// `input` through the relaxed parser (`FromStr`, serde) and the strict one.
fn parse_line(input: &str) -> String {
    let relaxed = input.parse::<OffsetDateTime>();
    assert_eq!(OffsetDateTime::parse_rfc3339(input), relaxed, "{input:?}");
    let relaxed = match relaxed {
        Ok(value) => format!("ok {} {}", value_text(value), json(value)),
        Err(e) => format!("err {e}"),
    };
    let strict = match OffsetDateTime::parse_rfc3339_strict(input) {
        Ok(value) => format!("ok {} {}", value_text(value), value.to_rfc3339_secs(false)),
        Err(_) => "err".to_owned(),
    };
    format!("{input:?} | {relaxed} | {strict}")
}

fn date_outcome(result: Result<Date, ParseError>) -> String {
    match result {
        Ok(date) => format!("ok {}", date_text(date)),
        Err(ParseError::OutOfRange) => "range".to_owned(),
        Err(_) => "err".to_owned(),
    }
}

/// `input` through [`parse_date`] and [`parse_date_ymd`].
fn date_parse_line(input: &str) -> String {
    format!(
        "{input:?} {} {}",
        date_outcome(parse_date(input)),
        date_outcome(parse_date_ymd(input))
    )
}

#[derive(Serialize)]
struct Wrapped(#[serde(with = "super::serde_date")] Date);

// ---- date-times ----------------------------------------------------------------

#[test]
fn text_forms_match_chrono() {
    let mut rng = Rng(1);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (secs, nanos, offset) = sample(&mut rng);
            let v = ours_of(secs, nanos, offset);
            format!(
                "{secs} {nanos} {offset} | {} | {v} | {v:?} | {} | {} | {}",
                json(v),
                v.to_rfc3339(),
                v.to_rfc3339_secs(false),
                v.to_rfc3339_secs(true)
            )
        })
        .collect();
    check_golden(include_str!("golden/text_forms.txt"), &lines);
}

#[test]
fn fields_match_chrono() {
    let mut rng = Rng(2);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (secs, nanos, offset) = sample(&mut rng);
            let ours = ours_of(secs, nanos, offset);
            let what = format!("{secs} {nanos} {offset}");

            let back = OffsetDateTime::from_local(ours.local(), offset).unwrap();
            assert_eq!(back, ours, "{what}");
            assert_eq!(back.offset_seconds(), offset, "{what}");
            if nanos == 0 {
                assert_eq!(OffsetDateTime::from_unix(secs, offset), Some(ours));
                assert_eq!(from_unix(secs), Some(ours.timestamp()));
            }

            let (date, time) = (ours.local_date(), ours.local_time());
            format!(
                "{what} | {} | {} {} {} {} {} {} {}",
                value_text(ours),
                date.year(),
                date.month(),
                date.day(),
                time.hour(),
                time.minute(),
                time.second(),
                time.subsec_nanosecond()
            )
        })
        .collect();
    check_golden(include_str!("golden/fields.txt"), &lines);
}

#[test]
fn parsing_matches_chrono() {
    let mut rng = Rng(3);
    let mut lines = Vec::new();
    for _ in 0..SAMPLES {
        let (secs, nanos, offset) = sample(&mut rng);
        let json = json(ours_of(secs, nanos, offset));
        let canonical = json.trim_matches('"');
        lines.extend(variants(canonical).iter().map(|input| parse_line(input)));
        // The serde path and its round trip (offsets with seconds come back
        // rounded; past +23:59:30 chrono cannot read back what it wrote, and
        // neither can we).
        let back = match serde_json::from_str::<OffsetDateTime>(&json) {
            Ok(value) => format!("ok {} {}", value_text(value), self::json(value)),
            Err(e) => format!("err {e}"),
        };
        lines.push(format!("serde {json} | {back}"));
    }
    check_golden(include_str!("golden/parsing.txt"), &lines);
}

#[test]
fn mangled_strings_fail_or_pass_like_chrono() {
    let mut rng = Rng(4);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (secs, nanos, offset) = sample(&mut rng);
            let canonical = ours_of(secs, nanos, offset).to_rfc3339();
            parse_line(&mangle(&mut rng, &canonical, DATE_TIME_ALPHABET))
        })
        .collect();
    check_golden(include_str!("golden/mangled.txt"), &lines);
}

#[test]
fn hand_picked_strings_parse_like_chrono() {
    let lines: Vec<String> = HAND_PICKED.iter().map(|input| parse_line(input)).collect();
    check_golden(include_str!("golden/hand_picked.txt"), &lines);
}

#[test]
fn equality_ordering_and_hash_follow_the_instant() {
    let mut rng = Rng(5);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let a = sample(&mut rng);
            let mut b = sample(&mut rng);
            if rng.below(2) == 0 {
                // The same instant written with another offset.
                b = (a.0, a.1, b.2);
            }
            let (oa, ob) = (ours_of(a.0, a.1, a.2), ours_of(b.0, b.1, b.2));
            if oa == ob {
                assert_eq!(hash_of(&oa), hash_of(&ob), "{a:?} {b:?}");
            }
            format!(
                "{a:?} {b:?} | {:?} {:?} {}",
                oa.cmp(&ob),
                oa.partial_cmp(&ob),
                oa == ob
            )
        })
        .collect();
    check_golden(include_str!("golden/ordering.txt"), &lines);
}

#[test]
fn offsets_outside_a_day_are_refused_like_chrono() {
    // chrono's `FixedOffset::east_opt` on each.
    for (offset, accepted) in [
        (-86_401, false),
        (-86_400, false),
        (-86_399, true),
        (-1, true),
        (0, true),
        (1, true),
        (86_399, true),
        (86_400, false),
        (86_401, false),
        (i32::MIN, false),
    ] {
        assert_eq!(
            OffsetDateTime::from_unix(0, offset).is_some(),
            accepted,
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
    // chrono's `timestamp()` of the same instant.
    assert_eq!(unix_seconds(half_before), -2);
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

#[test]
fn dates_read_and_write_like_chrono() {
    let mut rng = Rng(11);
    let mut lines = Vec::new();
    for _ in 0..SAMPLES {
        let date = sample_date(&mut rng);
        let text = date_text(date);
        assert_eq!(parse_date(&text), Ok(date));
        assert_eq!(parse_date_ymd(&text), Ok(date));
        lines.push(format!(
            "{text} | {}",
            serde_json::to_string(&Wrapped(date)).unwrap()
        ));
        for input in [
            text.clone(),
            format!(" {text} "),
            text.replace("-0", "-"),
            format!("+{text}"),
            mangle(&mut rng, &text, DATE_ALPHABET),
        ] {
            lines.push(date_parse_line(&input));
        }
    }
    check_golden(include_str!("golden/dates.txt"), &lines);
}

#[test]
fn hand_picked_dates_parse_like_chrono() {
    let lines: Vec<String> = HAND_PICKED_DATES
        .iter()
        .map(|input| date_parse_line(input))
        .collect();
    check_golden(include_str!("golden/hand_picked_dates.txt"), &lines);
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
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (a, b) = (sample_date(&mut rng), sample_date(&mut rng));
            let n = rng.range(-1_000_000, 1_000_000);
            let sum = add_days(a, n).map_or_else(|| "none".to_owned(), date_text);
            format!(
                "{} {} {n} | {} | {sum}",
                date_text(a),
                date_text(b),
                days_between(a, b)
            )
        })
        .collect();
    check_golden(include_str!("golden/day_arithmetic.txt"), &lines);
}
