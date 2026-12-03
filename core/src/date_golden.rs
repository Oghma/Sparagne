//! Golden tests on how dates cross the FFI and on the loan due dates, written
//! from the behaviour of the date library the crate was built on. The
//! expected text lives in `core/tests/golden/`; a change in it is a change in
//! what Swift sees. `SPARAGNE_UPDATE_GOLDEN=1` rewrites the files instead of
//! comparing, for a deliberate change only.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::{fmt::Write as _, path::PathBuf};

use jiff::civil::Date;

use crate::{
    OffsetDateTime,
    ffi::{
        lift_naive_date, lift_offset_date_time, lift_utc_date_time, lower_naive_date,
        lower_offset_date_time, lower_utc_date_time,
    },
    loan::math::due_dates,
};

/// Compares `actual` with `core/tests/golden/<name>`, or writes it there when
/// `SPARAGNE_UPDATE_GOLDEN` is set.
pub(crate) fn check(name: &str, actual: &str) {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/golden")
        .join(name);
    if std::env::var_os("SPARAGNE_UPDATE_GOLDEN").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, actual).unwrap();
        return;
    }
    let expected =
        std::fs::read_to_string(&path).unwrap_or_else(|err| panic!("{}: {err}", path.display()));
    if expected != actual {
        let first = expected
            .lines()
            .zip(actual.lines())
            .position(|(e, a)| e != a)
            .unwrap_or_else(|| expected.lines().count().min(actual.lines().count()));
        panic!(
            "{name} differs from the golden file, first at line {}:\n  expected: {:?}\n  actual:   {:?}",
            first + 1,
            expected.lines().nth(first),
            actual.lines().nth(first),
        );
    }
}

/// The instants the FFI golden lowers: offsets east and west, half hours,
/// UTC, fractions of every length, before 1970, the ends of the calendar and
/// an offset with seconds (Rome's local mean time). Left out on purpose:
/// leap seconds (`23:59:60`) and instants after 9999-12-30T22:00Z, which
/// nothing the app writes can hold.
pub(crate) fn sample_instants() -> Vec<(String, OffsetDateTime)> {
    let mut out: Vec<(String, OffsetDateTime)> = [
        "2026-09-16T10:54:40+02:00",
        "2026-09-16T10:54:40-04:00",
        "2026-09-16T10:54:40+05:30",
        "2026-09-16T10:54:40Z",
        "2026-09-16T10:54:40+00:00",
        "2026-09-16T10:54:40.5+02:00",
        "2026-09-16T10:54:40.250+02:00",
        "2026-09-16T10:54:40.123456+02:00",
        "2026-09-16T10:54:40.123456789+02:00",
        "2026-09-16T10:54:40.999999999-04:00",
        "2026-09-16T10:54:40.000000001Z",
        "1969-12-31T23:59:59.5Z",
        "1969-12-31T23:59:59.999999999+01:00",
        "1900-01-01T00:00:00+01:00",
        "1880-05-01T10:00:00+00:49",
        "0001-01-01T00:00:00Z",
        "0001-01-01T00:00:00+05:30",
        "9999-12-30T12:00:00.999999999-04:00",
        "9999-12-30T21:59:59Z",
    ]
    .iter()
    .map(|text| {
        (
            (*text).to_string(),
            OffsetDateTime::parse_rfc3339_strict(text).unwrap(),
        )
    })
    .collect();
    for (label, offset_secs, local) in [
        ("lmt rome +00:49:56", 2996, "1880-05-01T10:00:00"),
        ("offset -00:00:30", -30, "1950-06-15T12:00:00.75"),
        ("offset +23:59:59", 86_399, "2026-01-01T00:00:00"),
        ("offset -23:59:59", -86_399, "2026-01-01T00:00:00"),
    ] {
        out.push((
            label.to_string(),
            OffsetDateTime::from_local(local.parse().unwrap(), offset_secs).unwrap(),
        ));
    }
    out
}

/// Strings Swift could send for a date-time, canonical and not.
const LIFT_DATE_TIMES: [&str; 30] = [
    "2026-09-16T10:54:40+02:00",
    "2026-09-16T10:54:40-04:00",
    "2026-09-16T10:54:40+05:30",
    "2026-09-16T10:54:40Z",
    "2026-09-16T10:54:40z",
    "2026-09-16T10:54:40+00:00",
    "2026-09-16T10:54:40-00:00",
    "2026-09-16t10:54:40+02:00",
    "2026-09-16 10:54:40+02:00",
    "2026-09-16T10:54:40.5+02:00",
    "2026-09-16T10:54:40.123456789+02:00",
    "2026-09-16T10:54:40.1234567891+02:00",
    "2026-09-16T10:54:40,5+02:00",
    "2026-09-16T10:54:40+0200",
    "2026-09-16T10:54:40+02",
    "2026-09-16T10:54:40 UTC",
    "2026-09-16T10:54:40UTC",
    "2026-09-16T10:54:40",
    "2026-09-16T10:54+02:00",
    "2026-09-16",
    " 2026-09-16T10:54:40+02:00",
    "2026-09-16T10:54:40+02:00 ",
    "",
    "2026-02-30T10:54:40+02:00",
    "2026-09-16T24:00:00+02:00",
    "1969-12-31T23:59:59.5Z",
    "1880-05-01T10:00:00+00:49",
    "0001-01-01T00:00:00Z",
    "9999-12-30T12:00:00.999999999-04:00",
    "2026-09-16T10:54:40+24:00",
];

/// Strings Swift could send for a calendar date.
const LIFT_DATES: [&str; 16] = [
    "2026-09-01",
    "2026-9-1",
    "2026-09-1",
    "+2026-09-01",
    " 2026-09-01",
    "2026-09-01 ",
    "20260901",
    "2026-02-29",
    "2024-02-29",
    "2026-09-01T00:00:00",
    "2026/09/01",
    "0001-01-01",
    "0999-05-05",
    "1969-12-31",
    "9999-12-31",
    "",
];

#[test]
fn ffi_scalars_match_the_golden_file() {
    let mut out = String::new();

    out.push_str("# lower OffsetDateTime / UtcDateTime\n");
    for (label, value) in sample_instants() {
        writeln!(
            out,
            "{label} => offset={} utc={}",
            lower_offset_date_time(&value),
            lower_utc_date_time(&to_utc(value)),
        )
        .unwrap();
    }

    out.push_str("\n# lift OffsetDateTime\n");
    for text in LIFT_DATE_TIMES {
        let shown = match lift_offset_date_time(text) {
            Ok(value) => format!(
                "ok {} unix={} offset={}",
                lower_offset_date_time(&value),
                value.unix_seconds(),
                value.offset_seconds()
            ),
            Err(err) => format!("err {err}"),
        };
        writeln!(out, "{text:?} => {shown}").unwrap();
    }

    out.push_str("\n# lift UtcDateTime\n");
    for text in LIFT_DATE_TIMES {
        let shown = match lift_utc_date_time(text) {
            Ok(value) => format!(
                "ok {} unix={}",
                lower_utc_date_time(&value),
                value.timestamp()
            ),
            Err(err) => format!("err {err}"),
        };
        writeln!(out, "{text:?} => {shown}").unwrap();
    }

    out.push_str("\n# lift and lower NaiveDate\n");
    for text in LIFT_DATES {
        let shown = match lift_naive_date(text) {
            Ok(value) => format!("ok {}", lower_naive_date(&value)),
            Err(err) => format!("err {err}"),
        };
        writeln!(out, "{text:?} => {shown}").unwrap();
    }

    check("ffi_scalars.txt", &out);
}

#[test]
fn a_lowered_date_time_lifts_back_to_the_same_second() {
    for (label, value) in sample_instants() {
        let lifted = lift_offset_date_time(&lower_offset_date_time(&value));
        // Lowering drops the fraction and rounds the offset to the minute but
        // keeps the wall clock, so an offset with seconds (local mean time)
        // comes back as another instant, and one within 30 s of a day is
        // lowered as `±24:00`, which does not lift: the golden file pins both.
        let offset = value.offset_seconds();
        if offset % 60 == 0 {
            assert_eq!(
                lifted.unwrap().unix_seconds(),
                value.unix_seconds(),
                "{label}"
            );
        } else if offset.abs() > 86_340 {
            assert!(lifted.is_err(), "{label}");
        } else {
            assert_ne!(
                lifted.unwrap().unix_seconds(),
                value.unix_seconds(),
                "{label}"
            );
        }
        let utc = to_utc(value);
        let lifted = lift_utc_date_time(&lower_utc_date_time(&utc)).unwrap();
        assert_eq!(lifted.timestamp(), utc.timestamp(), "{label}");
    }
}

/// The same instant as the chrono `DateTime<Utc>` the FFI still carries.
fn to_utc(value: OffsetDateTime) -> chrono::DateTime<chrono::Utc> {
    let nanos = value.local_time().subsec_nanosecond();
    chrono::DateTime::from_timestamp(value.unix_seconds(), u32::try_from(nanos).unwrap()).unwrap()
}

fn date(y: i16, m: i8, d: i8) -> Date {
    Date::new(y, m, d).unwrap()
}

#[test]
fn loan_due_dates_match_the_golden_file() {
    let mut out = String::new();
    for (first, months) in [
        (date(2024, 1, 31), 14),
        (date(2024, 1, 30), 3),
        (date(2024, 1, 29), 3),
        (date(2023, 1, 29), 3),
        (date(2023, 12, 29), 4),
        (date(2027, 12, 30), 4),
        (date(2026, 11, 15), 3),
        (date(1969, 11, 30), 4),
        (date(1899, 12, 31), 3),
        (date(1, 1, 31), 3),
        (date(9999, 10, 31), 3),
        (date(2026, 1, 31), 0),
        (date(2026, 1, 1), 1),
    ] {
        let dates = due_dates(first, months);
        let shown: Vec<String> = dates.iter().map(lower_naive_date).collect();
        writeln!(
            out,
            "{} x{months} => [{}]",
            lower_naive_date(&first),
            shown.join(", ")
        )
        .unwrap();
    }
    let long = due_dates(date(2026, 1, 31), 600);
    writeln!(
        out,
        "2026-01-31 x600 => len={} last={}",
        long.len(),
        lower_naive_date(long.last().unwrap())
    )
    .unwrap();
    check("loan_due_dates.txt", &out);
}
