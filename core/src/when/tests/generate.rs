//! Writes the golden files from chrono 0.4.45:
//! `cargo test -p sparagne_core when::tests::generate -- --ignored`.
//! The same generators as the tests, with chrono's values in place of ours.
use chrono::format::ParseErrorKind;
use chrono::{
    DateTime as ChronoDateTime, Datelike, FixedOffset, NaiveDate, SecondsFormat, Timelike,
};

use super::*;

type Chrono = ChronoDateTime<FixedOffset>;

fn chrono_of(secs: i64, nanos: u32, offset: i32) -> Chrono {
    ChronoDateTime::from_timestamp(secs, nanos)
        .unwrap()
        .with_timezone(&FixedOffset::east_opt(offset).unwrap())
}

fn c_json(value: &Chrono) -> String {
    serde_json::to_string(value).unwrap()
}

fn c_value_text(value: &Chrono) -> String {
    format!(
        "{} {} {}",
        value.timestamp(),
        value.nanosecond(),
        value.offset().local_minus_utc()
    )
}

/// A leap second as the same fraction one second earlier, as jiff holds it.
fn unleap(value: Chrono) -> Chrono {
    if value.nanosecond() < 1_000_000_000 {
        return value;
    }
    ChronoDateTime::from_timestamp(value.timestamp(), value.nanosecond() - 1_000_000_000)
        .unwrap()
        .with_timezone(value.offset())
}

fn beyond_jiff(value: &Chrono) -> bool {
    !(-9999..=9999).contains(&value.year()) || Timestamp::from_second(value.timestamp()).is_err()
}

fn c_parse_line(input: &str) -> String {
    let relaxed = match input.parse::<Chrono>() {
        Ok(value) if beyond_jiff(&value) => "err input is out of range".to_owned(),
        Ok(value) => {
            let value = unleap(value);
            format!("ok {} {}", c_value_text(&value), c_json(&value))
        }
        Err(e) => format!("err {e}"),
    };
    let strict = match Chrono::parse_from_rfc3339(input) {
        Ok(value) if Timestamp::from_second(value.timestamp()).is_err() => "err".to_owned(),
        Ok(value) => {
            let value = unleap(value);
            format!(
                "ok {} {}",
                c_value_text(&value),
                value.to_rfc3339_opts(SecondsFormat::Secs, false)
            )
        }
        Err(_) => "err".to_owned(),
    };
    format!("{input:?} | {relaxed} | {strict}")
}

fn c_date(date: Date) -> NaiveDate {
    NaiveDate::from_ymd_opt(
        i32::from(date.year()),
        u32::try_from(date.month()).unwrap(),
        u32::try_from(date.day()).unwrap(),
    )
    .unwrap()
}

fn c_date_outcome(result: chrono::ParseResult<NaiveDate>) -> String {
    match result {
        Ok(date) if !(-9999..=9999).contains(&date.year()) => "range".to_owned(),
        Ok(date) => format!("ok {date}"),
        Err(e) if e.kind() == ParseErrorKind::OutOfRange => "range".to_owned(),
        Err(_) => "err".to_owned(),
    }
}

fn c_date_parse_line(input: &str) -> String {
    format!(
        "{input:?} {} {}",
        c_date_outcome(input.parse::<NaiveDate>()),
        c_date_outcome(NaiveDate::parse_from_str(input, "%Y-%m-%d"))
    )
}

/// Writes `lines` to `golden/<name>`, listing the first `listed` in full.
fn write(name: &str, about: &str, lines: &[String], listed: usize) {
    let mut out = String::new();
    for line in about.lines() {
        out.push_str(&format!("# {line}\n"));
    }
    out.push_str(
        "# Written from chrono 0.4.45; the header counts and digests every line,\n\
         # the lines below it are the first ones.\n",
    );
    out.push_str(&header(lines));
    out.push('\n');
    for line in lines.iter().take(listed) {
        out.push_str(line);
        out.push('\n');
    }
    let path = format!("{}/src/when/golden/{name}", env!("CARGO_MANIFEST_DIR"));
    std::fs::write(path, out).unwrap();
}

#[test]
#[ignore = "writes the golden files; needs chrono"]
fn golden_files() {
    let mut rng = Rng(1);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (secs, nanos, offset) = sample(&mut rng);
            let c = chrono_of(secs, nanos, offset);
            assert_eq!(c.to_string(), format!("{c}"));
            format!(
                "{secs} {nanos} {offset} | {} | {c} | {c:?} | {} | {} | {}",
                c_json(&c),
                c.to_rfc3339(),
                c.to_rfc3339_opts(SecondsFormat::Secs, false),
                c.to_rfc3339_opts(SecondsFormat::Secs, true)
            )
        })
        .collect();
    write(
        "text_forms.txt",
        "secs nanos offset | serde JSON | Display | Debug | to_rfc3339 |\n\
         to_rfc3339_opts(Secs, false) | to_rfc3339_opts(Secs, true)",
        &lines,
        200,
    );

    let mut rng = Rng(2);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (secs, nanos, offset) = sample(&mut rng);
            let c = chrono_of(secs, nanos, offset);
            format!(
                "{secs} {nanos} {offset} | {} | {} {} {} {} {} {} {}",
                c_value_text(&c),
                c.year(),
                c.month(),
                c.day(),
                c.hour(),
                c.minute(),
                c.second(),
                c.nanosecond()
            )
        })
        .collect();
    write(
        "fields.txt",
        "secs nanos offset | timestamp nanosecond offset | local year month day\n\
         hour minute second nanosecond",
        &lines,
        200,
    );

    let mut rng = Rng(3);
    let mut lines = Vec::new();
    for _ in 0..SAMPLES {
        let (secs, nanos, offset) = sample(&mut rng);
        let json = c_json(&chrono_of(secs, nanos, offset));
        let canonical = json.trim_matches('"');
        lines.extend(variants(canonical).iter().map(|input| c_parse_line(input)));
        let back = match serde_json::from_str::<Chrono>(&json) {
            Ok(value) => {
                assert!(!beyond_jiff(&value) && value.nanosecond() < 1_000_000_000);
                format!("ok {} {}", c_value_text(&value), c_json(&value))
            }
            Err(e) => format!("err {e}"),
        };
        lines.push(format!("serde {json} | {back}"));
    }
    write(
        "parsing.txt",
        "Relaxed spellings of each serde string, then the serde string read back.\n\
         input | FromStr: ok timestamp nanosecond offset JSON, or err message |\n\
         parse_from_rfc3339: ok timestamp nanosecond offset to_rfc3339_opts(Secs), or err\n\
         serde JSON | ok timestamp nanosecond offset JSON, or err message",
        &lines,
        240,
    );

    let mut rng = Rng(4);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (secs, nanos, offset) = sample(&mut rng);
            let canonical = chrono_of(secs, nanos, offset).to_rfc3339();
            c_parse_line(&mangle(&mut rng, &canonical, DATE_TIME_ALPHABET))
        })
        .collect();
    write(
        "mangled.txt",
        "to_rfc3339 strings with one to three edits; columns as in parsing.txt.",
        &lines,
        300,
    );

    let lines: Vec<String> = HAND_PICKED
        .iter()
        .map(|input| c_parse_line(input))
        .collect();
    write(
        "hand_picked.txt",
        "Hand-picked inputs; columns as in parsing.txt.",
        &lines,
        lines.len(),
    );

    let mut rng = Rng(5);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let a = sample(&mut rng);
            let mut b = sample(&mut rng);
            if rng.below(2) == 0 {
                b = (a.0, a.1, b.2);
            }
            let (ca, cb) = (chrono_of(a.0, a.1, a.2), chrono_of(b.0, b.1, b.2));
            format!(
                "{a:?} {b:?} | {:?} {:?} {}",
                ca.cmp(&cb),
                ca.partial_cmp(&cb),
                ca == cb
            )
        })
        .collect();
    write(
        "ordering.txt",
        "(secs, nanos, offset) twice | cmp partial_cmp ==",
        &lines,
        200,
    );

    let mut rng = Rng(11);
    let mut lines = Vec::new();
    for _ in 0..SAMPLES {
        let c = c_date(sample_date(&mut rng));
        let text = c.to_string();
        assert_eq!(text, c.format("%Y-%m-%d").to_string());
        lines.push(format!("{text} | {}", serde_json::to_string(&c).unwrap()));
        for input in [
            text.clone(),
            format!(" {text} "),
            text.replace("-0", "-"),
            format!("+{text}"),
            mangle(&mut rng, &text, DATE_ALPHABET),
        ] {
            lines.push(c_date_parse_line(&input));
        }
    }
    let about = "Each date: Display | serde JSON, then inputs made from it.\n\
                 input | from_str | parse_from_str(\"%Y-%m-%d\"): ok date, range (out of\n\
                 range, or a year past ±9999) or err";
    write("dates.txt", about, &lines, 240);

    let lines: Vec<String> = HAND_PICKED_DATES
        .iter()
        .map(|input| c_date_parse_line(input))
        .collect();
    write(
        "hand_picked_dates.txt",
        "Hand-picked inputs; columns as in dates.txt.",
        &lines,
        lines.len(),
    );

    let mut rng = Rng(12);
    let lines: Vec<String> = (0..SAMPLES)
        .map(|_| {
            let (a, b) = (c_date(sample_date(&mut rng)), c_date(sample_date(&mut rng)));
            let n = rng.range(-1_000_000, 1_000_000);
            let sum = a
                .checked_add_signed(chrono::TimeDelta::try_days(n).unwrap())
                .filter(|d| (-9999..=9999).contains(&d.year()))
                .map_or_else(|| "none".to_owned(), |d| d.to_string());
            format!("{a} {b} {n} | {} | {sum}", (b - a).num_days())
        })
        .collect();
    write(
        "day_arithmetic.txt",
        "a b n | (b - a).num_days() | a + n days, or none (past ±9999 or overflow)",
        &lines,
        300,
    );
}
