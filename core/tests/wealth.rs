//! Acceptance tests for the net-worth summary: the wallets, the homes at
//! their deed price and the loans' residual debt, for the household and for
//! each person at their owner shares, with hand-checked figures. Every
//! summary is also checked against its identities: each person's figures sum
//! to the household's, and `net_worth = liquid_net_worth + Σ equity`.
//!
//! Homes, loan owners and the loan-home link are written straight into the
//! tables: their commands are refused until they are implemented, and the
//! summary only reads the tables.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::*;
use jiff::civil::Date;
use rusqlite::{Connection, params};
use sparagne_core::{
    Command, Core, Entry, WealthSummary, WealthTotals,
    loan::{LoanInstallment, LoanTerms},
};
use uuid::Uuid;

/// 2026-04-20: four monthly installments from 2026-01-15 are due.
fn today() -> Date {
    day(2026, 4, 20)
}

/// `principal` at 0% in `months` from 2026-01-15: each installment is
/// `principal / months`, so the residual is easy to check by hand.
fn interest_free(principal: i64, months: u32) -> LoanTerms {
    LoanTerms {
        installment: LoanInstallment::Computed,
        ..loan_terms(principal, 0, months, day(2026, 1, 15))
    }
}

struct Vault {
    _db: TempDb,
    conn: Connection,
    core: Core,
    vault: Uuid,
    cash: Uuid,
}

impl Vault {
    fn new(label: &str) -> Self {
        let db = TempDb::new(label);
        let mut core = Core::open(db.path()).unwrap();
        let vault = create_vault(&mut core, "alice", "Main");
        let cash = run(&mut core, vault, wallet_cmd("Cash", 0))
            .result_id
            .unwrap();
        let conn = Connection::open(db.path()).unwrap();
        Self {
            _db: db,
            conn,
            core,
            vault,
            cash,
        }
    }

    fn run(&mut self, cmd: Command) -> Uuid {
        run(&mut self.core, self.vault, cmd)
            .result_id
            .unwrap_or_default()
    }

    fn wallet(&mut self, name: &str) -> Uuid {
        self.run(wallet_cmd(name, 0))
    }

    /// An entry of `amount` on `wallet` for `person`, on Unallocated.
    fn entry(wallet: Uuid, amount: i64, person: &str) -> Entry {
        Entry {
            person: Some(person.to_string()),
            ..entry(amount, Some(wallet), None, None, T0 + 60)
        }
    }

    fn income(&mut self, wallet: Uuid, amount: i64, person: &str) -> Uuid {
        self.run(Command::Income(Self::entry(wallet, amount, person)))
    }

    fn expense(&mut self, wallet: Uuid, amount: i64, person: &str) -> Uuid {
        self.run(Command::Expense(Self::entry(wallet, amount, person)))
    }

    fn loan(&mut self, name: &str, terms: LoanTerms) -> Uuid {
        self.run(loan_cmd(name, terms))
    }

    /// A home as `CreateAsset` will write it.
    fn home(&self, name: &str, value: i64, acquired_on: Date, owners: &[(&str, u32)]) -> Uuid {
        let id = Uuid::now_v7();
        self.conn
            .execute(
                "INSERT INTO assets
                    (id, vault_id, kind, name, note, value, acquired_on, owners,
                     archived_at, created_by, created_at)
                 VALUES (?1, ?2, 'home', ?3, NULL, ?4, ?5, ?6, NULL, 'alice', 0)",
                params![
                    id,
                    self.vault,
                    name,
                    value,
                    acquired_on.to_string(),
                    owners_json(owners)
                ],
            )
            .unwrap();
        id
    }

    fn archive_home(&self, id: Uuid) {
        self.conn
            .execute(
                "UPDATE assets SET archived_at = 1 WHERE id = ?1",
                params![id],
            )
            .unwrap();
    }

    /// What `SetLoanAsset` will write.
    fn put_on(&self, loan: Uuid, home: Option<Uuid>) {
        self.conn
            .execute(
                "UPDATE loans SET asset_id = ?1 WHERE id = ?2",
                params![home, loan],
            )
            .unwrap();
    }

    /// What `SetLoanOwners` will write.
    fn set_owners(&self, loan: Uuid, owners: &[(&str, u32)]) {
        self.conn
            .execute(
                "UPDATE loans SET owners = ?1 WHERE id = ?2",
                params![owners_json(owners), loan],
            )
            .unwrap();
    }

    /// The summary on [`today`], its identities checked.
    fn summary(&self) -> WealthSummary {
        let summary = self.core.wealth_summary(self.vault, today()).unwrap();
        check_identities(&summary);
        summary
    }
}

fn owners_json(owners: &[(&str, u32)]) -> String {
    let list: Vec<_> = owners
        .iter()
        .map(|(person, share_bp)| serde_json::json!({ "person": person, "share_bp": share_bp }))
        .collect();
    serde_json::Value::Array(list).to_string()
}

fn totals(liquidity: i64, assets_value: i64, debt: i64, house_debt: i64) -> WealthTotals {
    WealthTotals {
        liquidity,
        assets_value,
        debt,
        house_debt,
        other_debt: debt - house_debt,
        net_worth: liquidity + assets_value - debt,
        liquid_net_worth: liquidity - (debt - house_debt),
        ..WealthTotals::default()
    }
}

/// Σ persons = household for every figure, per home and per loan too;
/// `net_worth = liquid_net_worth + Σ equity`; each figure as its formula.
fn check_identities(summary: &WealthSummary) {
    let check = |t: &WealthTotals, equity: i64| {
        assert_eq!(t.other_debt, t.debt - t.house_debt);
        assert_eq!(t.net_worth, t.liquidity + t.assets_value - t.debt);
        assert_eq!(t.liquid_net_worth, t.liquidity - t.other_debt);
        assert_eq!(t.net_worth, t.liquid_net_worth + equity);
    };
    let h = &summary.household;
    check(h, summary.houses.iter().map(|house| house.equity).sum());
    let sum =
        |f: fn(&WealthTotals) -> i64| -> i64 { summary.people.iter().map(|p| f(&p.totals)).sum() };
    assert_eq!(sum(|t| t.liquidity), h.liquidity);
    assert_eq!(sum(|t| t.assets_value), h.assets_value);
    assert_eq!(sum(|t| t.debt), h.debt);
    assert_eq!(sum(|t| t.house_debt), h.house_debt);
    assert_eq!(sum(|t| t.net_worth), h.net_worth);
    assert_eq!(sum(|t| t.liquid_net_worth), h.liquid_net_worth);
    for person in &summary.people {
        check(
            &person.totals,
            person.houses.iter().map(|part| part.equity_part).sum(),
        );
        for part in &person.houses {
            assert_eq!(part.equity_part, part.value_part - part.debt_part);
        }
    }
    for house in &summary.houses {
        assert_eq!(house.equity, house.value - house.debt);
        let parts = summary
            .people
            .iter()
            .flat_map(|p| &p.houses)
            .filter(|part| part.asset_id == house.asset_id);
        let (value, debt) = parts.fold((0, 0), |(v, d), part| {
            (v + part.value_part, d + part.debt_part)
        });
        assert_eq!((value, debt), (house.value, house.debt));
    }
}

fn person<'a>(summary: &'a WealthSummary, name: &str) -> &'a sparagne_core::PersonWealth {
    summary
        .people
        .iter()
        .find(|p| p.person == name)
        .unwrap_or_else(|| panic!("{name} is not in the summary"))
}

fn names(summary: &WealthSummary) -> Vec<&str> {
    summary.people.iter().map(|p| p.person.as_str()).collect()
}

// ---------------------------------------------------------------------------
// Liquidity
// ---------------------------------------------------------------------------

#[test]
fn an_empty_vault_is_worth_nothing() {
    let v = Vault::new("wealth-empty");
    let summary = v.summary();
    assert_eq!(summary.household, WealthTotals::default());
    assert!(summary.people.is_empty());
    assert!(summary.houses.is_empty());
}

#[test]
fn liquidity_is_the_active_wallets_and_each_persons_rows_on_them() {
    let mut v = Vault::new("wealth-liquidity");
    let cash = v.cash;
    let ing = v.wallet("Ing");
    let old = v.wallet("Old");
    v.income(cash, 100_000, "matteo");
    v.expense(cash, 20_000, "matteo");
    v.income(ing, 50_000, "elisa");
    v.run(Command::Refund(Vault::entry(ing, 1_500, "elisa")));
    let voided = v.expense(ing, 9_999, "elisa");
    v.run(Command::VoidTransaction {
        transaction_id: voided,
    });
    // alice's transfers: Cash → Ing nets to zero for her across two active
    // wallets; the money she moved through Old, archived since, stays out.
    v.run(Command::TransferWallet {
        amount: 30_000,
        from_wallet_id: cash,
        to_wallet_id: ing,
        note: None,
        occurred_at: at(T0 + 120),
    });
    v.income(old, 7_000, "elisa");
    v.run(Command::TransferWallet {
        amount: 7_000,
        from_wallet_id: old,
        to_wallet_id: cash,
        note: None,
        occurred_at: at(T0 + 180),
    });
    v.run(Command::ArchiveWallet { wallet_id: old });

    let summary = v.summary();
    // Cash 100.000 − 20.000 − 30.000 + 7.000; Ing 50.000 + 1.500 + 30.000.
    assert_eq!(summary.household, totals(57_000 + 81_500, 0, 0, 0));
    assert_eq!(names(&summary), ["alice", "elisa", "matteo"]);
    // alice: −30.000 + 30.000 on Cash/Ing, + 7.000 into Cash from Old.
    assert_eq!(person(&summary, "alice").totals, totals(7_000, 0, 0, 0));
    // elisa's 7.000 on Old is out with the wallet.
    assert_eq!(person(&summary, "elisa").totals, totals(51_500, 0, 0, 0));
    assert_eq!(person(&summary, "matteo").totals, totals(80_000, 0, 0, 0));
}

#[test]
fn an_opening_balance_is_its_authors_money() {
    let mut v = Vault::new("wealth-opening");
    v.run(wallet_cmd("Ing", 12_345));
    let summary = v.summary();
    assert_eq!(summary.household.liquidity, 12_345);
    assert_eq!(person(&summary, "alice").totals.liquidity, 12_345);
}

// ---------------------------------------------------------------------------
// Homes and loans
// ---------------------------------------------------------------------------

#[test]
fn a_home_and_its_mortgage_split_by_the_deed_shares_and_a_car_loan_by_its_own() {
    let mut v = Vault::new("wealth-demo");
    let cash = v.cash;
    v.income(cash, 1_000_000, "matteo");
    v.income(cash, 400_000, "elisa");
    let casa = v.home(
        "Casa",
        25_000_000,
        day(2025, 6, 1),
        &[("matteo", 5_000), ("elisa", 5_000)],
    );
    // 120.000,00 over 120 months: 1.000,00 a month, four due by today.
    let mutuo = v.loan("Mutuo", interest_free(12_000_000, 120));
    v.put_on(mutuo, Some(casa));
    // Its own owners are kept but ignored while it is on an active home.
    v.set_owners(mutuo, &[("alice", 10_000)]);
    // 12.000,00 over 12 months, all matteo's.
    let auto = v.loan("Auto", interest_free(1_200_000, 12));
    v.set_owners(auto, &[("matteo", 10_000)]);

    let summary = v.summary();
    assert_eq!(
        summary.household,
        totals(1_400_000, 25_000_000, 11_600_000 + 800_000, 11_600_000)
    );
    assert_eq!(summary.houses.len(), 1);
    let house = &summary.houses[0];
    assert_eq!(
        (house.asset_id, house.value, house.debt, house.equity),
        (casa, 25_000_000, 11_600_000, 13_400_000)
    );
    assert_eq!(house.loan_ids, [mutuo]);

    assert_eq!(names(&summary), ["elisa", "matteo"]);
    let matteo = person(&summary, "matteo");
    assert_eq!(
        matteo.totals,
        totals(1_000_000, 12_500_000, 5_800_000 + 800_000, 5_800_000)
    );
    assert_eq!(matteo.houses.len(), 1);
    let part = &matteo.houses[0];
    assert_eq!(
        (
            part.asset_id,
            part.share_bp,
            part.value_part,
            part.debt_part,
            part.equity_part
        ),
        (casa, 5_000, 12_500_000, 5_800_000, 6_700_000)
    );
    // Loans by name: Auto, then Mutuo.
    let loans: Vec<_> = matteo
        .loans
        .iter()
        .map(|l| (l.loan_id, l.share_bp, l.residual_part, l.next_payment_part))
        .collect();
    assert_eq!(
        loans,
        [
            (auto, 10_000, 800_000, Some(100_000)),
            (mutuo, 5_000, 5_800_000, Some(50_000)),
        ]
    );
    let elisa = person(&summary, "elisa");
    assert_eq!(
        elisa.totals,
        totals(400_000, 12_500_000, 5_800_000, 5_800_000)
    );
    assert_eq!(elisa.loans.len(), 1);
}

#[test]
fn a_loan_without_owners_is_its_authors() {
    let mut v = Vault::new("wealth-default-owner");
    v.loan("Auto", interest_free(1_200_000, 12));
    let summary = v.summary();
    assert_eq!(summary.household, totals(0, 0, 800_000, 0));
    assert_eq!(names(&summary), ["alice"]);
    assert_eq!(person(&summary, "alice").totals, totals(0, 0, 800_000, 0));
}

#[test]
fn a_home_counts_from_its_deed_date() {
    let mut v = Vault::new("wealth-future-home");
    let casa = v.home(
        "Casa",
        20_000_000,
        day(2026, 5, 1),
        &[("matteo", 5_000), ("elisa", 5_000)],
    );
    let mutuo = v.loan("Mutuo", interest_free(12_000_000, 120));
    v.put_on(mutuo, Some(casa));

    // Not bought yet: no value and its mortgage is other debt, still split
    // by the home's owners.
    let summary = v.summary();
    assert!(summary.houses.is_empty());
    assert_eq!(summary.household, totals(0, 0, 11_600_000, 0));
    assert_eq!(person(&summary, "elisa").totals, totals(0, 0, 5_800_000, 0));
    assert!(person(&summary, "elisa").houses.is_empty());

    // On the deed date it counts.
    let on_the_day = v.core.wealth_summary(v.vault, day(2026, 5, 1)).unwrap();
    check_identities(&on_the_day);
    assert_eq!(on_the_day.houses.len(), 1);
    assert_eq!(on_the_day.household.assets_value, 20_000_000);
}

#[test]
fn an_archived_home_counts_nothing_and_its_loans_go_back_to_their_own_owners() {
    let mut v = Vault::new("wealth-archived-home");
    let casa = v.home(
        "Casa",
        20_000_000,
        day(2025, 1, 1),
        &[("matteo", 5_000), ("elisa", 5_000)],
    );
    let mutuo = v.loan("Mutuo", interest_free(12_000_000, 120));
    v.put_on(mutuo, Some(casa));
    v.archive_home(casa);

    let summary = v.summary();
    assert!(summary.houses.is_empty());
    assert_eq!(summary.household, totals(0, 0, 11_600_000, 0));
    // Without owners of its own the loan is alice's, its author.
    assert_eq!(names(&summary), ["alice"]);
    assert_eq!(
        person(&summary, "alice").totals,
        totals(0, 0, 11_600_000, 0)
    );
}

#[test]
fn an_archived_loan_counts_nothing() {
    let mut v = Vault::new("wealth-archived-loan");
    let casa = v.home("Casa", 20_000_000, day(2025, 1, 1), &[("alice", 10_000)]);
    let mutuo = v.loan("Mutuo", interest_free(12_000_000, 120));
    v.put_on(mutuo, Some(casa));
    v.run(Command::ArchiveLoan { loan_id: mutuo });

    let summary = v.summary();
    assert_eq!(summary.household, totals(0, 20_000_000, 0, 0));
    assert_eq!(summary.houses[0].debt, 0);
    assert!(summary.houses[0].loan_ids.is_empty());
    assert!(person(&summary, "alice").loans.is_empty());
}

#[test]
fn an_underwater_home_has_negative_equity() {
    let mut v = Vault::new("wealth-underwater");
    let casa = v.home(
        "Casa",
        10_000_000,
        day(2025, 1, 1),
        &[("matteo", 5_000), ("elisa", 5_000)],
    );
    let mutuo = v.loan("Mutuo", interest_free(12_000_000, 120));
    v.put_on(mutuo, Some(casa));
    let summary = v.summary();
    assert_eq!(summary.houses[0].equity, -1_600_000);
    assert_eq!(person(&summary, "matteo").houses[0].equity_part, -800_000);
    assert_eq!(summary.household.net_worth, -1_600_000);
    assert_eq!(summary.household.liquid_net_worth, 0);
}

#[test]
fn several_loans_on_one_home_and_two_homes() {
    let mut v = Vault::new("wealth-two-homes");
    let casa = v.home(
        "casa",
        30_000_000,
        day(2025, 1, 1),
        &[("matteo", 7_000), ("elisa", 3_000)],
    );
    let mare = v.home("Al mare", 10_000_000, day(2025, 1, 1), &[("elisa", 10_000)]);
    let mutuo = v.loan("Mutuo", interest_free(12_000_000, 120));
    let lavori = v.loan("Lavori", interest_free(2_400_000, 24));
    let barca = v.loan("Mare", interest_free(1_200_000, 12));
    v.put_on(mutuo, Some(casa));
    v.put_on(lavori, Some(casa));
    v.put_on(barca, Some(mare));

    let summary = v.summary();
    // Homes by name, case aside: «Al mare», then «casa».
    let homes: Vec<_> = summary
        .houses
        .iter()
        .map(|h| (h.asset_id, h.value, h.debt, h.loan_ids.clone()))
        .collect();
    assert_eq!(
        homes,
        [
            (mare, 10_000_000, 800_000, vec![barca]),
            // Loans in the overview's order: Lavori, then Mutuo.
            (
                casa,
                30_000_000,
                2_000_000 + 11_600_000,
                vec![lavori, mutuo]
            ),
        ]
    );
    // matteo: 70% of casa and of both its loans.
    let matteo = person(&summary, "matteo");
    assert_eq!(
        matteo.totals,
        totals(0, 21_000_000, 1_400_000 + 8_120_000, 9_520_000)
    );
    let elisa = person(&summary, "elisa");
    assert_eq!(
        elisa.houses.iter().map(|p| p.asset_id).collect::<Vec<_>>(),
        [mare, casa]
    );
    assert_eq!(
        elisa.totals,
        totals(0, 19_000_000, 800_000 + 600_000 + 3_480_000, 4_880_000)
    );
}

// ---------------------------------------------------------------------------
// Splitting
// ---------------------------------------------------------------------------

#[test]
fn odd_cents_go_to_the_largest_remainders_then_to_the_name_that_sorts_first() {
    let v = Vault::new("wealth-cents");
    v.home(
        "Casa",
        100_001,
        day(2025, 1, 1),
        &[("matteo", 5_000), ("Elisa", 5_000)],
    );
    v.home(
        "Terzi",
        100,
        day(2025, 1, 1),
        &[("c", 3_333), ("b", 3_333), ("a", 3_334)],
    );
    let summary = v.summary();
    assert_eq!(names(&summary), ["a", "b", "c", "Elisa", "matteo"]);
    let value = |name: &str| person(&summary, name).totals.assets_value;
    // 50.000,5 each: the tie goes to Elisa, who sorts first case aside.
    assert_eq!((value("Elisa"), value("matteo")), (50_001, 50_000));
    // The one cent left goes to a, whose remainder is the largest.
    assert_eq!((value("a"), value("b"), value("c")), (34, 33, 33));
}

#[test]
fn a_person_with_shares_and_no_rows_is_listed() {
    let mut v = Vault::new("wealth-owner-only");
    let cash = v.cash;
    v.income(cash, 1_000, "matteo");
    v.home("Casa", 1_000_000, day(2025, 1, 1), &[("nonna", 10_000)]);
    let summary = v.summary();
    assert_eq!(names(&summary), ["matteo", "nonna"]);
    assert_eq!(person(&summary, "nonna").totals, totals(0, 1_000_000, 0, 0));
}

#[test]
fn another_vaults_homes_and_loans_stay_out() {
    let mut v = Vault::new("wealth-vaults");
    let other = create_vault(&mut v.core, "alice", "Altro");
    let loan = run(
        &mut v.core,
        other,
        loan_cmd("Mutuo", interest_free(1_200_000, 12)),
    )
    .result_id
    .unwrap();
    let id = Uuid::now_v7();
    v.conn
        .execute(
            "INSERT INTO assets
                (id, vault_id, kind, name, note, value, acquired_on, owners,
                 archived_at, created_by, created_at)
             VALUES (?1, ?2, 'home', 'Casa', NULL, 100, '2025-01-01', ?3, NULL, 'alice', 0)",
            params![id, other, owners_json(&[("alice", 10_000)])],
        )
        .unwrap();
    v.put_on(loan, Some(id));
    assert_eq!(
        v.summary(),
        WealthSummary {
            household: WealthTotals::default(),
            people: Vec::new(),
            houses: Vec::new(),
        }
    );
    let theirs = v.core.wealth_summary(other, today()).unwrap();
    check_identities(&theirs);
    assert_eq!(theirs.household, totals(0, 100, 800_000, 800_000));
}
