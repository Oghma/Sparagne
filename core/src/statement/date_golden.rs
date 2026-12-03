//! Golden matrix of [`parse_date`]: every built-in format and a list of
//! custom patterns, read in five timezones, with what the row keeps (`at`,
//! as the log stores it, plus its unix seconds and offset) and the `stamp`
//! its id is derived from. Written from the behaviour of the date library the
//! crate was built on; see `crate::date_golden` for how to update it.

#![allow(clippy::unwrap_used)]

use std::fmt::Write as _;

use chrono_tz::Tz;

use super::{StatementDateFormat, dates::parse_date};
use crate::date_golden::check;

const ZONES: [&str; 5] = [
    "Europe/Rome",
    "America/New_York",
    "UTC",
    "Australia/Lord_Howe",
    "Asia/Kolkata",
];

fn custom(pattern: &str) -> StatementDateFormat {
    StatementDateFormat::Custom {
        pattern: pattern.to_string(),
    }
}

/// Every format with the texts it is tried on, accepted and refused.
fn cases() -> Vec<(StatementDateFormat, Vec<&'static str>)> {
    vec![
        (
            StatementDateFormat::DateTimeUtc,
            vec![
                "2026-09-16 08:54:40 UTC",
                "2026-09-16 08:54:40 utc",
                "2026-09-16 08:54:40UTC",
                "2026-09-16T08:54:40Z",
                "2026-09-16T08:54:40.250Z",
                "2026-09-16T08:54:40.123456789Z",
                "2026-09-16 08:54:40",
                "2026-09-16 08:54",
                "2026-09-16T10:54:40+02:00",
                "2026-09-16T10:54:40.5-04:00",
                "2026-03-31 23:30:00 UTC",
                "2026-03-29 00:59:59 UTC",
                "2026-03-29 01:00:00 UTC",
                "2026-10-25 00:30:00 UTC",
                "2026-10-25 01:30:00 UTC",
                "1969-12-31 23:59:59.5 UTC",
                "1880-05-01 10:00:00 UTC",
                "0001-01-01 00:00:00 UTC",
                "9999-12-30 12:00:00 UTC",
                "  2026-09-16 08:54:40 UTC  ",
                "16/09/2026",
                "2026-09-16",
                "",
            ],
        ),
        (
            StatementDateFormat::IsoDate,
            vec![
                "2026-09-16",
                "2026-9-6",
                "2024-02-29",
                "2026-02-29",
                "2026-03-29",
                "2026-10-25",
                "2026-10-04",
                "2026-04-05",
                "1880-05-01",
                "1969-12-31",
                "0001-01-01",
                "9999-12-30",
                "2026-09-16T08:00",
                "16/09/2026",
                "",
            ],
        ),
        (
            StatementDateFormat::IsoDateTime,
            vec![
                "2026-09-16T08:54:40-04:00",
                "2026-09-16T08:54:40+05:30",
                "2026-09-16T08:54:40Z",
                "2026-09-16T08:54:40+00:00",
                "2026-09-16 08:54:40+0530",
                "2026-09-16T08:54:40.5+02:00",
                "2026-09-16T08:54:40.250+0200",
                "2026-09-16 08:54:40.123456789-04:00",
                "2026-09-16T08:54:40",
                "2026-09-16 08:54:40.5",
                "2026-09-16T08:54",
                "2026-12-16 08:54",
                // Rome: the skipped hour and the repeated one.
                "2026-03-29T02:00:00",
                "2026-03-29T02:30:00",
                "2026-03-29T02:59:59",
                "2026-03-29T03:00:00",
                "2026-10-25T02:30:00",
                "2026-10-25T03:00:00",
                // New York.
                "2026-03-08T02:30:00",
                "2026-11-01T01:30:00",
                // Lord Howe: a half-hour gap and fold.
                "2026-10-04T02:00:00",
                "2026-10-04T02:15:00",
                "2026-10-04T02:30:00",
                "2026-04-05T01:45:00",
                "2026-04-05T02:00:00",
                // Local mean time and the ends of the calendar.
                "1880-05-01T10:00:00",
                "1969-12-31T23:59:59.5",
                "0001-01-01T00:00:00",
                "9999-12-30T12:00:00",
                "2026-09-16T08:54:40 UTC",
                "2026-09-16",
                "",
            ],
        ),
        (
            StatementDateFormat::DayMonthYear,
            vec![
                "16/09/2026",
                "16.09.2026",
                "16-09-2026",
                "16/9/26",
                "1/2/99",
                "29/02/2024",
                "29/02/2026",
                "31/04/2026",
                "01/01/0001",
                "30/12/9999",
                "16/09",
                "16 09 2026",
                "1/2/203",
                "",
            ],
        ),
        (
            StatementDateFormat::MonthDayYear,
            vec!["09/16/2026", "2/29/24", "16/09/2026", "12.31.2026"],
        ),
        (
            custom("%d %b %Y %H:%M"),
            vec![
                "16 Sep 2026 07:05",
                "16 sep 2026 07:05",
                "16 September 2026 07:05",
                "16 Set 2026 07:05",
                "29 Mar 2026 02:30",
            ],
        ),
        (
            custom("%d %B %Y"),
            vec!["16 September 2026", "16 Sep 2026", "16 settembre 2026"],
        ),
        (
            custom("%e %b %Y"),
            vec![" 6 Sep 2026", "6 Sep 2026", "16 Sep 2026"],
        ),
        (custom("%Y%m%d"), vec!["20260916", "2026916", "202609160"]),
        (
            custom("%y-%m-%d"),
            vec!["26-09-16", "99-12-31", "69-01-01", "68-01-01"],
        ),
        (
            custom("%d/%m/%Y %H:%M:%S%.f"),
            vec![
                "16/09/2026 07:05:09",
                "16/09/2026 07:05:09.5",
                "16/09/2026 07:05:09.123456789",
            ],
        ),
        (
            custom("%d/%m/%Y %H:%M:%S%.3f"),
            vec!["16/09/2026 07:05:09.250", "16/09/2026 07:05:09.5"],
        ),
        (
            custom("%d.%m.%Y %H:%M %z"),
            vec![
                "16.09.2026 07:05 +0000",
                "16.09.2026 07:05 +0530",
                "16.09.2026 07:05 -04:00",
                "16.09.2026 07:05 Z",
            ],
        ),
        (
            custom("%d-%m-%Y %H:%M %:z"),
            vec!["16-09-2026 07:05 +02:00", "16-09-2026 07:05 +0200"],
        ),
        (
            custom("%Y-%m-%dT%H:%M:%S%#z"),
            vec!["2026-09-16T07:05:00+02", "2026-09-16T07:05:00+02:00"],
        ),
        (
            custom("%d/%m/%Y %I:%M %p"),
            vec!["16/09/2026 07:05 PM", "16/09/2026 07:05 am"],
        ),
        (
            custom("%A %d %B %Y"),
            vec!["Wednesday 16 September 2026", "Monday 16 September 2026"],
        ),
        (
            custom("%a, %d %b %Y %H:%M:%S %z"),
            vec!["Wed, 16 Sep 2026 07:05:00 +0200"],
        ),
        (custom("%j/%Y"), vec!["259/2026"]),
        (custom("%s"), vec!["1789563880"]),
        (
            custom("%d/%m/%Y"),
            vec!["16/09/2026", "16/09/2026 07:05", "2026-09-16"],
        ),
        (custom("%H:%M"), vec!["07:05"]),
        (custom("%Y-%m-%d %H"), vec!["2026-09-16 07"]),
        (custom("%Q"), vec!["2026"]),
        (custom(""), vec!["2026-09-16", ""]),
        (custom("  "), vec!["2026-09-16"]),
    ]
}

#[test]
fn parse_date_matches_the_golden_file() {
    let mut out = String::new();
    for zone in ZONES {
        let tz: Tz = zone.parse().unwrap();
        writeln!(out, "# {zone}").unwrap();
        for (format, texts) in cases() {
            for text in texts {
                let shown = match parse_date(text, &format, tz) {
                    Ok(date) => format!(
                        "at={} unix={} offset={} stamp={}",
                        serde_json::to_string(&date.at).unwrap(),
                        date.at.timestamp(),
                        date.at.offset().local_minus_utc(),
                        date.stamp
                    ),
                    Err(message) => format!("err {message}"),
                };
                writeln!(out, "{format:?} {text:?} => {shown}").unwrap();
            }
        }
        out.push('\n');
    }
    check("parse_date.txt", &out);
}
