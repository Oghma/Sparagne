#![allow(clippy::unwrap_used, clippy::expect_used)]

use super::*;

fn eur() -> Currency {
    Currency::Eur
}

fn parse_ok(input: &str) -> QuickAdd {
    parse(input, eur()).unwrap_or_else(|e| panic!("expected Ok for {input:?}, got {e}"))
}

fn parse_err(input: &str) -> QuickAddError {
    parse(input, eur()).expect_err(&format!("expected Err for {input:?}"))
}

#[test]
fn sign_forms() {
    for (line, sign, minor, words) in [
        ("12.50 bar", TransactionKind::Expense, 1250, "bar"),
        ("-12.50 bar", TransactionKind::Expense, 1250, "bar"),
        ("- 12.50 bar", TransactionKind::Expense, 1250, "bar"),
        (
            "+1000 stipendio",
            TransactionKind::Income,
            100_000,
            "stipendio",
        ),
        ("+ 5 gift", TransactionKind::Income, 500, "gift"),
        ("r3,20 rimborso", TransactionKind::Refund, 320, "rimborso"),
        ("r 3.20 rimborso", TransactionKind::Refund, 320, "rimborso"),
        ("R 3.20 rimborso", TransactionKind::Refund, 320, "rimborso"),
        ("R3.20 rimborso", TransactionKind::Refund, 320, "rimborso"),
    ] {
        match parse_ok(line) {
            QuickAdd::Entry {
                kind, amount, note, ..
            } => {
                assert_eq!(kind, sign, "{line}");
                assert_eq!(amount, minor, "{line}");
                assert_eq!(note.as_deref(), Some(words), "{line}");
            }
            other => panic!("unexpected {other:?}"),
        }
    }
}

#[test]
fn amounts_may_group_thousands_with_dots() {
    for (token, minor) in [
        ("12.50", 1_250),
        ("12,50", 1_250),
        ("1.400", 140_000),
        ("2.448,53", 244_853),
        ("4.250,00", 425_000),
    ] {
        for line in [
            format!("{token} affitto"),
            format!("+{token} affitto"),
            format!("r{token} affitto"),
            format!("tw> {token} @a @b affitto"),
        ] {
            match parse_ok(&line) {
                QuickAdd::Entry { amount, note, .. }
                | QuickAdd::TransferWallet { amount, note, .. } => {
                    assert_eq!(amount, minor, "{line}");
                    assert_eq!(note.as_deref(), Some("affitto"), "{line}");
                }
                other => panic!("unexpected {other:?}"),
            }
        }
    }
    for line in ["1,234 x", "10,000 x", "1,234.56 x", "tw> 1,234 @a @b"] {
        assert!(
            matches!(parse_err(line), QuickAddError::InvalidAmount { .. }),
            "{line}"
        );
    }
}

#[test]
fn markers_in_any_order_and_note_collected() {
    match parse_ok("15 pizza >groceries @cash #food") {
        QuickAdd::Entry {
            category,
            wallet,
            flow,
            note,
            ..
        } => {
            assert_eq!(category.as_deref(), Some("food"));
            assert_eq!(wallet.as_deref(), Some("cash"));
            assert_eq!(flow.as_deref(), Some("groceries"));
            assert_eq!(note.as_deref(), Some("pizza"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn markers_before_note_words_still_resolve() {
    match parse_ok("12.50 #food bar caffè") {
        QuickAdd::Entry { category, note, .. } => {
            assert_eq!(category.as_deref(), Some("food"));
            assert_eq!(note.as_deref(), Some("bar caffè"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn bare_marker_stays_in_note() {
    match parse_ok("10 price is # not a category") {
        QuickAdd::Entry { category, note, .. } => {
            assert_eq!(category, None);
            assert_eq!(note.as_deref(), Some("price is # not a category"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn duplicate_markers_are_errors() {
    for (line, marker) in [
        ("15 pizza #food #snack", '#'),
        ("15 pizza @cash @card", '@'),
        ("15 pizza >ufficio >casa", '>'),
    ] {
        assert_eq!(parse_err(line), QuickAddError::duplicate_marker(marker));
    }
}

#[test]
fn a_bang_before_a_name_is_the_person() {
    match parse_ok("-24 cena !elisa #ristoranti") {
        QuickAdd::Entry {
            person,
            note,
            category,
            ..
        } => {
            assert_eq!(person.as_deref(), Some("elisa"));
            assert_eq!(note.as_deref(), Some("cena"));
            assert_eq!(category.as_deref(), Some("ristoranti"));
        }
        other => panic!("unexpected {other:?}"),
    }
    // A digit counts as well as a letter, and so does a letter with an
    // accent.
    for (line, name) in [("5 !2b", "2b"), ("5 !élise", "élise")] {
        match parse_ok(line) {
            QuickAdd::Entry { person, .. } => assert_eq!(person.as_deref(), Some(name)),
            other => panic!("unexpected {other:?}"),
        }
    }
}

#[test]
fn a_bang_without_a_name_stays_in_the_note() {
    match parse_ok("5 che caldo ! !!! !? wow!") {
        QuickAdd::Entry { person, note, .. } => {
            assert_eq!(person, None);
            assert_eq!(note.as_deref(), Some("che caldo ! !!! !? wow!"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn duplicate_person_marker_is_an_error() {
    assert_eq!(
        parse_err("24 cena !elisa !matteo"),
        QuickAddError::duplicate_marker('!')
    );
    // An exclamation after the person is still just note text.
    assert!(matches!(
        parse_ok("24 cena !elisa !!!"),
        QuickAdd::Entry { person: Some(_), note: Some(note), .. } if note == "cena !!!"
    ));
}

/// What `word` finds among `names`.
fn found(word: &str, names: &[&str]) -> Option<String> {
    let names: Vec<String> = names.iter().map(ToString::to_string).collect();
    match_name(word, &names)
}

#[test]
fn a_whole_name_with_dashes_wins_over_the_longer_ones_that_hold_it() {
    let names = [
        "Conto corrente",
        "Conto corrente 2",
        "Vecchio conto corrente",
    ];
    for (word, name) in [
        ("conto-corrente", Some("Conto corrente")),
        ("Conto-Corrente-2", Some("Conto corrente 2")),
        ("vecchio-conto-corrente", Some("Vecchio conto corrente")),
        ("conto_corrente", Some("Conto corrente")),
        // Part of a name, with a dash in it or not.
        ("vecchio-c", Some("Vecchio conto corrente")),
        ("corrente-2", Some("Conto corrente 2")),
        ("2", Some("Conto corrente 2")),
        ("conto", None),
        ("corrente", None),
        ("conto-c", None),
        ("conto-corrente-3", None),
        // No words at all find nothing, not everything.
        ("-", None),
        ("--", None),
        ("_", None),
    ] {
        assert_eq!(found(word, &names).as_deref(), name, "{word}");
    }
    assert_eq!(found("-", &["Cash"]), None);
}

#[test]
fn a_name_with_a_dash_is_told_from_the_one_with_a_space() {
    let names = ["Conto corrente", "Conto-corrente", "Conto-corrente 2"];
    assert_eq!(found("conto-corrente", &names).as_deref(), Some(names[1]));
    assert_eq!(found("conto_corrente", &names).as_deref(), Some(names[0]));
    assert_eq!(found("conto-corrente-2", &names).as_deref(), Some(names[2]));
    // The whole name also before one that starts with the word as typed.
    let names = ["Conto corrente", "Conto-corrente 2"];
    assert_eq!(found("conto-corrente", &names).as_deref(), Some(names[0]));
}

#[test]
fn a_part_of_a_name_read_as_it_is_comes_before_its_dashes_as_spaces() {
    // «a-b» is in the first name as typed, and starts the second as a space.
    assert_eq!(found("a-b", &["x a-b", "a b c"]).as_deref(), Some("x a-b"));
    assert_eq!(
        found("casa", &["-casa", "casale"]).as_deref(),
        Some("casale")
    );
}

#[test]
fn transfer_wallet_basic() {
    match parse_ok("tw>50 @bank @cash spostamento") {
        QuickAdd::TransferWallet {
            amount,
            from,
            to,
            note,
            ..
        } => {
            assert_eq!(amount, 5000);
            assert_eq!(from, "bank");
            assert_eq!(to, "cash");
            assert_eq!(note.as_deref(), Some("spostamento"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn transfer_wallet_case_insensitive_prefix() {
    match parse_ok("TW>50 @bank @cash") {
        QuickAdd::TransferWallet { amount, .. } => assert_eq!(amount, 5000),
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn transfer_flow_basic() {
    match parse_ok("tf>30 >food >savings rialloco") {
        QuickAdd::TransferFlow {
            amount,
            from,
            to,
            note,
            ..
        } => {
            assert_eq!(amount, 3000);
            assert_eq!(from, "food");
            assert_eq!(to, "savings");
            assert_eq!(note.as_deref(), Some("rialloco"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn transfer_errors() {
    for (line, error) in [
        ("tw>50 @bank", QuickAddError::missing_transfer_target('@')),
        ("tf>50 >food", QuickAddError::missing_transfer_target('>')),
        (
            "tw>50 @bank @cash #food",
            QuickAddError::marker_not_allowed('#'),
        ),
        (
            "tw>50 @bank @cash >food",
            QuickAddError::marker_not_allowed('>'),
        ),
        (
            "tf>50 >food >savings @cash",
            QuickAddError::marker_not_allowed('@'),
        ),
    ] {
        assert_eq!(parse_err(line), error, "{line}");
    }
}

#[test]
fn transfers_reject_the_person_marker_but_keep_an_exclamation() {
    assert_eq!(
        parse_err("tw>50 @bank @cash !elisa"),
        QuickAddError::marker_not_allowed('!')
    );
    assert_eq!(
        parse_err("tf>50 >food >savings !elisa"),
        QuickAddError::marker_not_allowed('!')
    );
    match parse_ok("tw>50 @bank @cash finalmente !") {
        QuickAdd::TransferWallet { note, .. } => {
            assert_eq!(note.as_deref(), Some("finalmente !"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn date_today_and_yesterday_it_and_en() {
    for token in ["oggi", "today", "OGGI"] {
        match parse_ok(&format!("10 lunch {token}")) {
            QuickAdd::Entry { date, .. } => assert_eq!(date, Some(DateSpec::Today)),
            other => panic!("unexpected {other:?}"),
        }
    }
    for token in ["ieri", "yesterday", "IERI"] {
        match parse_ok(&format!("10 lunch {token}")) {
            QuickAdd::Entry { date, .. } => assert_eq!(date, Some(DateSpec::Yesterday)),
            other => panic!("unexpected {other:?}"),
        }
    }
}

#[test]
fn date_forms() {
    let march_12 = DateSpec::Date(Date::new(2024, 3, 12).unwrap());
    for (token, spec) in [
        ("-3d", DateSpec::DaysAgo(3)),
        ("12/03", DateSpec::DayMonth { day: 12, month: 3 }),
        ("12/03/2024", march_12),
        ("2024-03-12", march_12),
    ] {
        match parse_ok(&format!("10 lunch {token}")) {
            QuickAdd::Entry { date, .. } => assert_eq!(date, Some(spec), "{token}"),
            other => panic!("unexpected {other:?}"),
        }
    }
}

#[test]
fn a_year_below_100_is_in_this_century_however_it_is_written() {
    for (token, year) in [
        ("12/03/24", 2024),
        ("12/03/2024", 2024),
        ("12/03/0024", 2024),
        ("0024-03-12", 2024),
        ("12/03/0100", 100),
    ] {
        assert_eq!(
            try_parse_date_token(token),
            Some(Ok(DateSpec::Date(Date::constant(year, 3, 12)))),
            "{token:?}"
        );
    }
}

/// Read in a field on its own, with March 2026 on screen on 23 September.
fn read_on(text: &str, month: Option<Date>) -> Option<String> {
    read_day(text, month, Date::constant(2026, 9, 23)).map(|day| day.to_string())
}

#[test]
fn a_day_on_its_own_is_the_one_a_line_means() {
    for text in [
        "oggi",
        "Ieri",
        "yesterday",
        "-3d",
        "5/9",
        "30/10",
        "5/9/26",
        "5/9/2025",
        "2026-09-05",
        "29/02/2024",
        "-0d",
        "31/02/2024",
        "pizza",
        "29",
        "5.9",
        "5-9",
        "",
    ] {
        let on_a_line = match parse(&format!("1 {text}"), eur()) {
            Ok(QuickAdd::Entry { date, .. }) => date
                .and_then(|spec| spec.resolve(Date::constant(2026, 9, 23)).ok())
                .map(|day| day.to_string()),
            _ => None,
        };
        assert_eq!(read_on(text, None), on_a_line, "{text:?}");
    }
}

#[test]
fn a_month_on_screen_places_a_day_without_one() {
    let march = Some(Date::constant(2026, 3, 1));
    for (text, day) in [
        // The words of a line.
        ("ieri", "2026-09-22"),
        (" Oggi ", "2026-09-23"),
        ("yesterday", "2026-09-22"),
        ("-3d", "2026-09-20"),
        ("2025-08-29", "2025-08-29"),
        // The month and the year on screen.
        ("29", "2026-03-29"),
        ("07", "2026-03-07"),
        ("29/8", "2026-08-29"),
        ("31/12", "2026-12-31"),
        ("29/8/2025", "2025-08-29"),
        ("29/8/25", "2025-08-29"),
        ("29/8/0025", "2025-08-29"),
        // Numbers apart by something else, or with something around them.
        ("29.8", "2026-08-29"),
        ("29-8", "2026-08-29"),
        ("29 8", "2026-08-29"),
        ("29 / 8 / 2025", "2025-08-29"),
        ("29.8.2025", "2025-08-29"),
        ("29-8-2025", "2025-08-29"),
        ("29/", "2026-03-29"),
        ("-3", "2026-03-03"),
    ] {
        assert_eq!(read_on(text, march).as_deref(), Some(day), "{text:?}");
    }
    for text in [
        "",
        "x",
        "0",
        "32",
        "31/4",
        "29/13",
        "29/2",
        "-0d",
        "29 ago",
        "29/8/202",
        "29/8/2025/1",
        "2026/8/29",
        "ieri 3",
        "99999999999999999999",
    ] {
        assert_eq!(read_on(text, march), None, "{text:?}");
    }
}

#[test]
fn invalid_dates_are_errors() {
    for token in ["-0d", "31/02/2024"] {
        assert!(
            matches!(
                parse_err(&format!("10 lunch {token}")),
                QuickAddError::InvalidDate { .. }
            ),
            "{token}"
        );
    }
}

#[test]
fn duplicate_date_token_is_an_error() {
    assert_eq!(
        parse_err("10 lunch oggi ieri"),
        QuickAddError::duplicate_date()
    );
}

#[test]
fn date_token_removed_from_note() {
    match parse_ok("10 lunch with friends oggi") {
        QuickAdd::Entry { note, date, .. } => {
            assert_eq!(note.as_deref(), Some("lunch with friends"));
            assert_eq!(date, Some(DateSpec::Today));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn note_collapses_extra_whitespace() {
    match parse_ok("10   lunch    with   friends") {
        QuickAdd::Entry { note, .. } => {
            assert_eq!(note.as_deref(), Some("lunch with friends"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn no_note_is_none() {
    match parse_ok("10") {
        QuickAdd::Entry { note, .. } => assert_eq!(note, None),
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn empty_input_is_an_error() {
    assert_eq!(parse_err(""), QuickAddError::empty_input());
    assert_eq!(parse_err("   "), QuickAddError::empty_input());
}

#[test]
fn only_a_sign_is_missing_amount() {
    assert_eq!(parse_err("-"), QuickAddError::missing_amount());
    assert_eq!(parse_err("+"), QuickAddError::missing_amount());
    assert_eq!(parse_err("r"), QuickAddError::missing_amount());
}

#[test]
fn invalid_amounts_are_errors() {
    // "rent" glued-refund-parses as amount "ent", which is not a number.
    for line in [
        "rent 50",
        "12.3456 x",
        "10,000 x",
        "-0.00 x",
        "99999999999999999999 x",
    ] {
        assert!(
            matches!(parse_err(line), QuickAddError::InvalidAmount { .. }),
            "{line}"
        );
    }
}

/// Every accepted word with the prefix it stands for.
const WORDS: [(&str, &str); 7] = [
    ("uscita", "-"),
    ("spesa", "-"),
    ("expense", "-"),
    ("entrata", "+"),
    ("income", "+"),
    ("rimborso", "r"),
    ("refund", "r"),
];

#[test]
fn a_kind_word_reads_as_its_prefix_whatever_the_case() {
    assert_eq!(WORDS.len(), KIND_WORDS.len());
    for (word, prefix) in WORDS {
        let capitalized = format!("{}{}", word[..1].to_uppercase(), &word[1..]);
        for written in [word.to_string(), word.to_uppercase(), capitalized] {
            for rest in [
                "12",
                "12,50 pizza",
                "1.400 affitto",
                "12 pizza #cibo @contanti >casa !elisa ieri",
                "12 rimborso spesa entrata",
            ] {
                assert_eq!(
                    parse_ok(&format!("{written} {rest}")),
                    parse_ok(&format!("{prefix}{rest}")),
                    "{written} {rest}"
                );
            }
        }
        assert_eq!(
            parse_ok(&format!("  {word}   12\tpizza ")),
            parse_ok(&format!("{prefix}12 pizza")),
            "{word}"
        );
    }
}

#[test]
fn a_kind_word_is_one_only_before_an_amount() {
    // After the amount it is the description, as any other word.
    for (word, _) in WORDS {
        for (line, note) in [
            (format!("12 {word}"), word.to_string()),
            (format!("12 {word} 5"), format!("{word} 5")),
            (format!("+12 {word} pizza"), format!("{word} pizza")),
        ] {
            match parse_ok(&line) {
                QuickAdd::Entry { note: read, .. } => assert_eq!(read, Some(note), "{line}"),
                other => panic!("unexpected {other:?}"),
            }
        }
        // With no amount after it, or glued to it, the line is the invalid
        // amount it has always been.
        let old = word.strip_prefix('r').unwrap_or(word);
        let error = QuickAddError::invalid_amount(parse_typed(old, eur()).unwrap_err());
        for rest in [
            "",
            " pizza",
            " pizza 12",
            " #cibo 12",
            " -",
            " + ",
            " -3d",
            " 5/9",
            " r12",
            " 12.3456",
        ] {
            assert_eq!(parse_err(&format!("{word}{rest}")), error, "{word}{rest}");
        }
        assert!(
            matches!(
                parse_err(&format!("{word}12")),
                QuickAddError::InvalidAmount { .. }
            ),
            "{word}12"
        );
    }
    // An amount that is one, but not above zero.
    assert_eq!(parse_err("rimborso 0"), parse_err("r0"));
}

#[test]
fn a_sign_after_a_kind_word_must_agree_with_it() {
    for (word, prefix) in WORDS {
        for sign in ['+', '-'] {
            for line in [
                format!("{word} {sign}12 pizza"),
                format!("{word} {sign} 12 pizza"),
            ] {
                if prefix == sign.to_string() {
                    assert_eq!(
                        parse_ok(&line),
                        parse_ok(&format!("{prefix}12 pizza")),
                        "{line}"
                    );
                } else {
                    let error = parse_err(&line);
                    assert_eq!(error.code(), "marker_not_allowed", "{line}");
                    assert_eq!(
                        error,
                        QuickAddError::sign_against_word(word, sign),
                        "{line}"
                    );
                }
            }
        }
    }
    assert_eq!(
        parse_err("Entrata -12").to_string(),
        "'Entrata' already says the kind: '-' is not allowed after it"
    );
}

#[test]
fn transfers_have_no_word() {
    for word in ["trasferimento", "giroconto", "transfer"] {
        assert!(
            matches!(
                parse_err(&format!("{word} 12 @a @b")),
                QuickAddError::InvalidAmount { .. }
            ),
            "{word}"
        );
    }
}
