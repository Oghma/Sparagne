//! Invariants of homes, owners and net worth, written against the contract
//! (the docs of `asset`, `wealth`, `LoanView`, the commands) before the
//! rules existed: which owner lists and asset commands are taken, whose a
//! loan is, and what `Core::wealth_summary` must add up to — every person's
//! figures summing to the household's, net worth being the liquid figure
//! plus the homes' equity, every split to the cent and the same on every
//! device. Everything goes through the public API; the summary is checked
//! against the other queries (`snapshot`, `assets`, `loans`,
//! `loan_overview`) and a split written here from the rules alone.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use std::collections::{BTreeMap, BTreeSet};

use common::{sync::other_vault, *};
use jiff::civil::Date;
use sparagne_core::{
    AssetKind, AssetPatch, AssetView, Command, DomainError, Entry, OwnerShare, PersonLoanPart,
    PersonPart, WealthSummary, WealthTotals,
    loan::{LoanTerms, LoanView, MAX_LOAN_AMOUNT, PrepaymentMode},
};
use uuid::Uuid;

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

/// xorshift64*, seeded once per test: the cases are the same on every run.
struct Gen(u64);

impl Gen {
    const fn new(seed: u64) -> Self {
        Self((seed << 1) | 1)
    }

    fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    /// Uniform in `lo..=hi`.
    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        let span = u64::try_from(hi - lo).unwrap() + 1;
        lo + i64::try_from(self.next_u64() % span).unwrap()
    }

    fn chance(&mut self, percent: i64) -> bool {
        self.range(0, 99) < percent
    }

    fn index(&mut self, len: usize) -> usize {
        usize::try_from(self.range(0, i64::try_from(len).unwrap() - 1)).unwrap()
    }

    fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.index(items.len())]
    }

    fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            let j = self.index(i + 1);
            items.swap(i, j);
        }
    }

    fn date(&mut self, from: Date, days: i64) -> Date {
        from.checked_add(jiff::Span::new().days(self.range(0, days)))
            .unwrap()
    }
}

fn u32_of(value: i64) -> u32 {
    u32::try_from(value).unwrap()
}

fn owners(list: &[(&str, u32)]) -> Vec<OwnerShare> {
    list.iter()
        .map(|(person, share_bp)| OwnerShare {
            person: (*person).to_string(),
            share_bp: *share_bp,
        })
        .collect()
}

fn half_each() -> Vec<OwnerShare> {
    owners(&[("matteo", 5_000), ("elisa", 5_000)])
}

fn home_cmd(name: &str, value: i64, acquired_on: Date, owners: &[OwnerShare]) -> Command {
    Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: name.to_string(),
        note: None,
        value,
        acquired_on,
        owners: owners.to_vec(),
    }
}

fn update_home(asset_id: Uuid, patch: AssetPatch) -> Command {
    Command::UpdateAsset { asset_id, patch }
}

fn set_owners(loan_id: Uuid, owners: &[OwnerShare]) -> Command {
    Command::SetLoanOwners {
        loan_id,
        owners: owners.to_vec(),
    }
}

fn put_on(loan_id: Uuid, asset_id: Option<Uuid>) -> Command {
    Command::SetLoanAsset { loan_id, asset_id }
}

/// `principal` at no interest in `months` installments from `first_due`:
/// the residual on any day is plain subtraction.
fn plain_loan(principal: i64, months: u32, first_due: Date) -> LoanTerms {
    loan_terms(principal, 0, months, first_due)
}

fn assets_of(fx: &Fx) -> Vec<AssetView> {
    fx.core.assets(fx.vault).unwrap()
}

fn asset_of(fx: &Fx, asset_id: Uuid) -> AssetView {
    assets_of(fx)
        .into_iter()
        .find(|asset| asset.id == asset_id)
        .unwrap()
}

fn loan_of(fx: &Fx, loan_id: Uuid) -> LoanView {
    loans_of(fx)
        .into_iter()
        .find(|loan| loan.id == loan_id)
        .unwrap()
}

/// `(effective owners, owners_set, asset_id)` of a loan.
fn whose(fx: &Fx, loan_id: Uuid) -> (Vec<OwnerShare>, bool, Option<Uuid>) {
    let loan = loan_of(fx, loan_id);
    (loan.owners, loan.owners_set, loan.asset_id)
}

fn summary_on(fx: &Fx, today: Date) -> WealthSummary {
    fx.core.wealth_summary(fx.vault, today).unwrap()
}

fn totals_of(summary: &WealthSummary, person: &str) -> WealthTotals {
    summary
        .people
        .iter()
        .find(|p| p.person == person)
        .unwrap_or_else(|| panic!("no figures for {person}"))
        .totals
}

/// An entry of `amount` on `wallet`, for `person` when given.
fn row(amount: i64, wallet: Uuid, person: Option<&str>) -> Entry {
    Entry {
        person: person.map(str::to_string),
        ..entry(amount, Some(wallet), None, None, T0 + 100)
    }
}

/// The stub every command not written yet answers with.
fn is_stub(err: &DomainError) -> bool {
    *err == DomainError::InvalidCommand("not implemented".to_string())
}

/// Runs `cmd` expecting a refusal on its merits: not the stub's, never a
/// storage error, and leaving the assets, the loans and the log as they
/// were.
#[track_caller]
fn refused(fx: &mut Fx, cmd: Command) -> DomainError {
    let before = (assets_of(fx), loans_of(fx));
    let seq = fx.core.last_seq(fx.vault).unwrap();
    let err = fx
        .try_run(cmd.clone())
        .expect_err(&format!("accepted: {cmd:?}"));
    assert!(!is_stub(&err), "not implemented: {cmd:?}");
    assert!(
        !matches!(err, DomainError::Storage(_)),
        "storage error {err:?} for {cmd:?}"
    );
    assert_eq!((assets_of(fx), loans_of(fx)), before);
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), seq);
    err
}

/// `amount` split among `owners` by largest remainder: each gets
/// `amount × share / 10.000` rounded down, and the cents left go one each
/// to the largest remainders, ties to the person that sorts first in
/// lowercase. The parts always sum to `amount`.
fn split(amount: i64, owners: &[OwnerShare]) -> BTreeMap<String, i64> {
    let mut parts: Vec<(String, i64, i128)> = owners
        .iter()
        .map(|owner| {
            let exact = i128::from(amount) * i128::from(owner.share_bp);
            (
                owner.person.trim().to_string(),
                i64::try_from(exact / 10_000).unwrap(),
                exact % 10_000,
            )
        })
        .collect();
    let left = amount - parts.iter().map(|part| part.1).sum::<i64>();
    parts.sort_by(|a, b| {
        b.2.cmp(&a.2)
            .then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase()))
    });
    for part in parts.iter_mut().take(usize::try_from(left).unwrap()) {
        part.1 += 1;
    }
    parts
        .into_iter()
        .map(|(person, part, _)| (person, part))
        .collect()
}

fn share_of(owners: &[OwnerShare], person: &str) -> Option<u32> {
    owners
        .iter()
        .find(|owner| owner.person.trim() == person)
        .map(|owner| owner.share_bp)
}

fn sorted(mut owners: Vec<OwnerShare>) -> Vec<OwnerShare> {
    owners.sort_by(|a, b| a.person.cmp(&b.person));
    owners
}

/// Checks everything a summary must add up to on `today`, against the
/// other queries, and returns it.
///
/// Household: liquidity is the active wallets; a home counts when active
/// and acquired by `today`; its debt is the residual of the active loans on
/// it; `debt` is every active loan's residual; the other figures follow.
/// People: each owner has its part of every counted home and of every
/// active loan at the loan's effective owners, to the cent; the figures of
/// a person follow from its parts; and the people sum to the household on
/// every figure.
#[track_caller]
fn check(fx: &Fx, today: Date) -> WealthSummary {
    let summary = summary_on(fx, today);
    let wallets = fx.core.snapshot(fx.vault).unwrap().wallets;
    let liquidity: i64 = wallets
        .iter()
        .filter(|wallet| !wallet.archived)
        .map(|wallet| wallet.balance)
        .sum();
    let assets = assets_of(fx);
    let counted: Vec<&AssetView> = assets
        .iter()
        .filter(|asset| !asset.archived && asset.acquired_on <= today)
        .collect();
    let overviews = fx.core.loan_overview(fx.vault, today).unwrap();
    let loans: Vec<LoanView> = loans_of(fx)
        .into_iter()
        .filter(|loan| !loan.archived)
        .collect();
    assert_eq!(
        overviews.iter().map(|o| o.loan_id).collect::<BTreeSet<_>>(),
        loans.iter().map(|loan| loan.id).collect::<BTreeSet<_>>()
    );
    let overview = |loan_id: Uuid| overviews.iter().find(|o| o.loan_id == loan_id).unwrap();
    let home_of = |loan: &LoanView| {
        loan.asset_id
            .and_then(|id| counted.iter().find(|asset| asset.id == id).copied())
    };

    // The homes, whole.
    let mut houses = summary.houses.clone();
    houses.sort_by_key(|house| house.asset_id);
    for house in &mut houses {
        house.loan_ids.sort();
    }
    let mut expected_houses = Vec::new();
    for asset in &counted {
        let mut loan_ids: Vec<Uuid> = loans
            .iter()
            .filter(|loan| loan.asset_id == Some(asset.id))
            .map(|loan| loan.id)
            .collect();
        loan_ids.sort();
        let debt: i64 = loan_ids.iter().map(|id| overview(*id).residual).sum();
        expected_houses.push(sparagne_core::HouseOverview {
            asset_id: asset.id,
            value: asset.value,
            debt,
            equity: asset.value - debt,
            loan_ids,
        });
    }
    expected_houses.sort_by_key(|house| house.asset_id);
    assert_eq!(houses, expected_houses);

    // The household.
    let assets_value: i64 = counted.iter().map(|asset| asset.value).sum();
    let debt: i64 = overviews.iter().map(|o| o.residual).sum();
    let house_debt: i64 = expected_houses.iter().map(|house| house.debt).sum();
    let equity: i64 = expected_houses.iter().map(|house| house.equity).sum();
    let household = WealthTotals {
        liquidity,
        assets_value,
        debt,
        house_debt,
        other_debt: debt - house_debt,
        net_worth: liquidity + assets_value - debt,
        liquid_net_worth: liquidity - (debt - house_debt),
    };
    assert_eq!(summary.household, household);
    assert_eq!(household.net_worth, household.liquid_net_worth + equity);

    // Each person's parts.
    let mut home_parts: BTreeMap<String, BTreeMap<Uuid, PersonPart>> = BTreeMap::new();
    let mut loan_parts: BTreeMap<String, BTreeMap<Uuid, PersonLoanPart>> = BTreeMap::new();
    let mut other_debt: BTreeMap<String, i64> = BTreeMap::new();
    for asset in &counted {
        for (person, value_part) in split(asset.value, &asset.owners) {
            let share_bp = share_of(&asset.owners, &person).unwrap();
            home_parts.entry(person).or_default().insert(
                asset.id,
                PersonPart {
                    asset_id: asset.id,
                    share_bp,
                    value_part,
                    debt_part: 0,
                    equity_part: value_part,
                },
            );
        }
    }
    for loan in &loans {
        let on = overview(loan.id);
        let home = home_of(loan);
        if let Some(asset) = home {
            // A loan on an active home is its owners'.
            assert_eq!(sorted(loan.owners.clone()), sorted(asset.owners.clone()));
        }
        let next = on.next_payment.map(|amount| split(amount, &loan.owners));
        for (person, residual_part) in split(on.residual, &loan.owners) {
            let share_bp = share_of(&loan.owners, &person).unwrap();
            loan_parts.entry(person.clone()).or_default().insert(
                loan.id,
                PersonLoanPart {
                    loan_id: loan.id,
                    share_bp,
                    residual_part,
                    next_payment_part: next.as_ref().map(|parts| parts[&person]),
                },
            );
            match home {
                Some(asset) => {
                    let part = home_parts
                        .get_mut(&person)
                        .and_then(|parts| parts.get_mut(&asset.id))
                        .unwrap();
                    part.debt_part += residual_part;
                    part.equity_part -= residual_part;
                }
                None => *other_debt.entry(person).or_default() += residual_part,
            }
        }
    }

    let names: Vec<&str> = summary.people.iter().map(|p| p.person.as_str()).collect();
    assert_eq!(
        names.iter().collect::<BTreeSet<_>>().len(),
        names.len(),
        "a person twice: {names:?}"
    );
    for owner in home_parts.keys().chain(loan_parts.keys()) {
        assert!(names.contains(&owner.as_str()), "no figures for {owner}");
    }
    let mut sum = WealthTotals::default();
    for person in &summary.people {
        let name = &person.person;
        let by_home = |parts: &[PersonPart]| -> BTreeMap<Uuid, PersonPart> {
            parts
                .iter()
                .map(|part| (part.asset_id, part.clone()))
                .collect()
        };
        let by_loan = |parts: &[PersonLoanPart]| -> BTreeMap<Uuid, PersonLoanPart> {
            parts
                .iter()
                .map(|part| (part.loan_id, part.clone()))
                .collect()
        };
        assert_eq!(by_home(&person.houses).len(), person.houses.len(), "{name}");
        assert_eq!(by_loan(&person.loans).len(), person.loans.len(), "{name}");
        assert_eq!(
            by_home(&person.houses),
            home_parts.get(name).cloned().unwrap_or_default(),
            "{name}'s homes"
        );
        assert_eq!(
            by_loan(&person.loans),
            loan_parts.get(name).cloned().unwrap_or_default(),
            "{name}'s loans"
        );
        let t = person.totals;
        let value: i64 = person.houses.iter().map(|part| part.value_part).sum();
        let on_homes: i64 = person.houses.iter().map(|part| part.debt_part).sum();
        let in_homes: i64 = person.houses.iter().map(|part| part.equity_part).sum();
        let owed: i64 = person.loans.iter().map(|part| part.residual_part).sum();
        assert_eq!(t.assets_value, value, "{name}");
        assert_eq!(t.debt, owed, "{name}");
        assert_eq!(t.house_debt, on_homes, "{name}");
        assert_eq!(t.other_debt, t.debt - t.house_debt, "{name}");
        assert_eq!(
            t.other_debt,
            other_debt.get(name).copied().unwrap_or(0),
            "{name}"
        );
        assert_eq!(t.net_worth, t.liquidity + t.assets_value - t.debt, "{name}");
        assert_eq!(t.liquid_net_worth, t.liquidity - t.other_debt, "{name}");
        assert_eq!(t.net_worth, t.liquid_net_worth + in_homes, "{name}");
        sum = WealthTotals {
            liquidity: sum.liquidity + t.liquidity,
            assets_value: sum.assets_value + t.assets_value,
            debt: sum.debt + t.debt,
            house_debt: sum.house_debt + t.house_debt,
            other_debt: sum.other_debt + t.other_debt,
            net_worth: sum.net_worth + t.net_worth,
            liquid_net_worth: sum.liquid_net_worth + t.liquid_net_worth,
        };
    }
    assert_eq!(sum, household, "the people do not sum to the household");
    summary
}

// ---------------------------------------------------------------------------
// The wire and the names
// ---------------------------------------------------------------------------

#[test]
fn the_new_commands_are_tagged_by_kind_and_an_asset_by_asset_kind() {
    let (loan, asset) = (Uuid::from_u128(1), Uuid::from_u128(2));
    let create = home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each());
    assert_eq!(
        serde_json::to_value(&create).unwrap(),
        serde_json::json!({
            "kind": "create_asset",
            "asset_kind": "home",
            "name": "Casa",
            "value": 25_000_000,
            "acquired_on": "2025-06-01",
            "owners": [
                { "person": "matteo", "share_bp": 5_000 },
                { "person": "elisa", "share_bp": 5_000 },
            ],
        })
    );
    let cases = [
        (
            set_owners(loan, &owners(&[("elisa", 10_000)])),
            serde_json::json!({
                "kind": "set_loan_owners",
                "loan_id": loan,
                "owners": [{ "person": "elisa", "share_bp": 10_000 }],
            }),
        ),
        (
            put_on(loan, Some(asset)),
            serde_json::json!({ "kind": "set_loan_asset", "loan_id": loan, "asset_id": asset }),
        ),
        (
            put_on(loan, None),
            serde_json::json!({ "kind": "set_loan_asset", "loan_id": loan, "asset_id": null }),
        ),
        (
            Command::ArchiveAsset { asset_id: asset },
            serde_json::json!({ "kind": "archive_asset", "asset_id": asset }),
        ),
        (
            Command::RestoreAsset { asset_id: asset },
            serde_json::json!({ "kind": "restore_asset", "asset_id": asset }),
        ),
    ];
    for (command, json) in cases {
        assert_eq!(serde_json::to_value(&command).unwrap(), json);
        assert_eq!(serde_json::from_value::<Command>(json).unwrap(), command);
        assert_eq!(command.occurred_at(), None);
    }
    let update = update_home(
        asset,
        AssetPatch {
            value: Some(1),
            ..AssetPatch::default()
        },
    );
    let json = serde_json::to_string(&update).unwrap();
    assert_eq!(serde_json::from_str::<Command>(&json).unwrap(), update);
    assert_eq!(update.kind_name(), "update_asset");
}

/// Every owner a command lists is a name the server checks; the commands
/// that list nobody name nobody.
#[test]
fn a_command_names_every_owner_it_lists() {
    let (loan, asset) = (Uuid::from_u128(1), Uuid::from_u128(2));
    let list = owners(&[("matteo", 2_000), ("elisa", 3_000), ("anna", 5_000)]);
    let names = vec!["matteo", "elisa", "anna"];
    assert_eq!(
        home_cmd("Casa", 1, day(2025, 6, 1), &list).named_people(),
        names
    );
    assert_eq!(set_owners(loan, &list).named_people(), names);
    let with_owners = update_home(
        asset,
        AssetPatch {
            owners: Some(list),
            ..AssetPatch::default()
        },
    );
    assert_eq!(with_owners.named_people(), names);
    let mut nobody = [
        update_home(
            asset,
            AssetPatch {
                name: Some("elisa".to_string()),
                ..AssetPatch::default()
            },
        ),
        put_on(loan, Some(asset)),
        Command::ArchiveAsset { asset_id: asset },
        Command::RestoreAsset { asset_id: asset },
    ];
    for command in &mut nobody {
        assert!(command.named_people().is_empty(), "{command:?}");
        assert!(!command.rename_person("elisa", "anna"), "{command:?}");
    }
}

/// An account renamed while its commands wait in the outbox: every list of
/// owners follows, and when the new name is already an owner the two
/// entries become one with both shares, so the list is still valid.
#[test]
fn renaming_an_owner_keeps_every_list_valid() {
    let names = ["anna", "bea", "carlo", "dora", "elena"];
    let mut rng = Gen::new(0x0A11CE);
    for case in 0..500 {
        let list = generated_owners(&mut rng, &names);
        let from = *rng.pick(&names);
        let to = *rng.pick(&names);
        let had = share_of(&list, from);
        let also = if from == to {
            None
        } else {
            share_of(&list, to)
        };
        let mut commands = [
            home_cmd("Casa", 1, day(2025, 6, 1), &list),
            set_owners(Uuid::from_u128(1), &list),
            update_home(
                Uuid::from_u128(2),
                AssetPatch {
                    owners: Some(list.clone()),
                    ..AssetPatch::default()
                },
            ),
        ];
        for command in &mut commands {
            assert_eq!(
                command.rename_person(from, to),
                had.is_some(),
                "case {case}"
            );
            let renamed: Vec<OwnerShare> = match &*command {
                Command::CreateAsset { owners, .. } | Command::SetLoanOwners { owners, .. } => {
                    owners.clone()
                }
                Command::UpdateAsset { patch, .. } => patch.owners.clone().unwrap(),
                other => panic!("{other:?}"),
            };
            let people: Vec<&str> = renamed.iter().map(|owner| owner.person.as_str()).collect();
            assert_eq!(command.named_people(), people, "case {case}");
            assert_eq!(
                people.iter().collect::<BTreeSet<_>>().len(),
                people.len(),
                "case {case}: {people:?}"
            );
            assert_eq!(
                renamed.iter().map(|owner| owner.share_bp).sum::<u32>(),
                10_000,
                "case {case}"
            );
            assert!(
                renamed.iter().all(|owner| owner.share_bp >= 1),
                "case {case}"
            );
            match had {
                Some(share) => {
                    assert_eq!(
                        share_of(&renamed, to),
                        Some(share + also.unwrap_or(0)),
                        "case {case}"
                    );
                    assert!(from == to || share_of(&renamed, from).is_none());
                }
                None => assert_eq!(renamed, list, "case {case}"),
            }
        }
    }
}

/// 1..=`people.len()` of `people`, in any order, with shares of at least
/// one basis point summing to 100%.
fn generated_owners(rng: &mut Gen, people: &[&str]) -> Vec<OwnerShare> {
    let mut names = people.to_vec();
    rng.shuffle(&mut names);
    let count = usize::try_from(rng.range(1, i64::try_from(names.len()).unwrap())).unwrap();
    let mut room = 10_000_i64;
    (0..count)
        .map(|index| {
            let left = i64::try_from(count - 1 - index).unwrap();
            let share = if left == 0 {
                room
            } else if rng.chance(30) {
                // Often a round split, where the cents tie.
                (room / (left + 1)).max(1)
            } else {
                rng.range(1, room - left)
            };
            room -= share;
            OwnerShare {
                person: names[index].to_string(),
                share_bp: u32_of(share),
            }
        })
        .collect()
}

// ---------------------------------------------------------------------------
// Owner lists and the asset commands
// ---------------------------------------------------------------------------

fn nine_owners() -> Vec<OwnerShare> {
    let names = ["a", "b", "c", "d", "e", "f", "g", "h", "i"];
    let mut list = owners(&names.map(|name| (name, 1_111)));
    list[8].share_bp = 1_112;
    list
}

fn bad_owner_lists() -> Vec<Vec<OwnerShare>> {
    vec![
        vec![],
        nine_owners(),
        owners(&[("", 10_000)]),
        owners(&[("   ", 10_000)]),
        owners(&[("matteo", 5_000), ("", 5_000)]),
        owners(&[("matteo", 5_000), ("matteo", 5_000)]),
        owners(&[("matteo", 10_000), ("elisa", 0)]),
        owners(&[("matteo", 0)]),
        owners(&[("matteo", 9_999)]),
        owners(&[("matteo", 10_001)]),
        owners(&[("matteo", 5_000), ("elisa", 4_999)]),
        owners(&[("matteo", 5_000), ("elisa", 5_001)]),
        owners(&[("matteo", 3_333), ("elisa", 3_333), ("anna", 3_333)]),
        owners(&[("matteo", u32::MAX), ("elisa", 10_001)]),
    ]
}

fn good_owner_lists() -> Vec<Vec<OwnerShare>> {
    let mut eight = nine_owners();
    eight.truncate(8);
    eight[7].share_bp = 2_223;
    vec![
        owners(&[("matteo", 10_000)]),
        half_each(),
        owners(&[("matteo", 7_000), ("elisa", 3_000)]),
        owners(&[("matteo", 3_333), ("elisa", 3_333), ("anna", 3_334)]),
        owners(&[("matteo", 1), ("elisa", 9_999)]),
        eight,
    ]
}

#[test]
#[ignore = "needs the asset commands"]
fn an_owner_list_names_one_to_eight_people_once_each_summing_to_the_whole() {
    let mut fx = setup();
    let home = fx.id(home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each()));
    let loan = fx.id(loan_cmd(
        "Auto",
        plain_loan(1_000_000, 10, day(2026, 1, 31)),
    ));
    for (index, list) in bad_owner_lists().into_iter().enumerate() {
        refused(
            &mut fx,
            home_cmd(&format!("Altra {index}"), 1_000, day(2025, 6, 1), &list),
        );
        refused(
            &mut fx,
            update_home(
                home,
                AssetPatch {
                    owners: Some(list.clone()),
                    ..AssetPatch::default()
                },
            ),
        );
        refused(&mut fx, set_owners(loan, &list));
    }
    assert_eq!(asset_of(&fx, home).owners, half_each());
    assert_eq!(
        whose(&fx, loan),
        (owners(&[("alice", 10_000)]), false, None)
    );

    for (index, list) in good_owner_lists().into_iter().enumerate() {
        let made = fx.id(home_cmd(
            &format!("Casa {index}"),
            1_000,
            day(2025, 6, 1),
            &list,
        ));
        // As the command set them, in its order.
        assert_eq!(asset_of(&fx, made).owners, list);
        fx.run(update_home(
            home,
            AssetPatch {
                owners: Some(list.clone()),
                ..AssetPatch::default()
            },
        ));
        assert_eq!(asset_of(&fx, home).owners, list);
        fx.run(set_owners(loan, &list));
        assert_eq!(whose(&fx, loan), (list, true, None));
    }
}

#[test]
#[ignore = "needs the asset commands"]
fn a_home_keeps_what_its_commands_said() {
    let mut fx = setup();
    let receipt = fx.run_as(
        "matteo",
        Command::CreateAsset {
            asset_kind: AssetKind::Home,
            name: "Casa".to_string(),
            note: Some("Via Roma 1".to_string()),
            value: 25_000_000,
            acquired_on: day(2025, 6, 1),
            owners: half_each(),
        },
    );
    // Its id is the command's.
    let home = receipt.result_id.unwrap();
    assert_eq!(home, receipt.command_id);
    let created = AssetView {
        id: home,
        kind: AssetKind::Home,
        name: "Casa".to_string(),
        note: Some("Via Roma 1".to_string()),
        value: 25_000_000,
        acquired_on: day(2025, 6, 1),
        owners: half_each(),
        archived: false,
        created_by: "matteo".to_string(),
    };
    assert_eq!(assets_of(&fx), vec![created.clone()]);

    // Only the fields a patch carries change; a blank note clears it.
    assert_eq!(
        fx.run(update_home(
            home,
            AssetPatch {
                value: Some(26_000_000),
                ..AssetPatch::default()
            },
        ))
        .result_id,
        None
    );
    fx.run_as(
        "elisa",
        update_home(
            home,
            AssetPatch {
                name: Some("Casa nuova".to_string()),
                note: Some("  ".to_string()),
                acquired_on: Some(day(2025, 7, 15)),
                owners: Some(owners(&[("elisa", 7_000), ("matteo", 3_000)])),
                ..AssetPatch::default()
            },
        ),
    );
    let updated = AssetView {
        name: "Casa nuova".to_string(),
        note: None,
        value: 26_000_000,
        acquired_on: day(2025, 7, 15),
        owners: owners(&[("elisa", 7_000), ("matteo", 3_000)]),
        ..created
    };
    assert_eq!(assets_of(&fx), vec![updated.clone()]);

    // Archived and restored: listed all along.
    fx.run(Command::ArchiveAsset { asset_id: home });
    assert_eq!(
        assets_of(&fx),
        vec![AssetView {
            archived: true,
            ..updated.clone()
        }]
    );
    fx.run(Command::RestoreAsset { asset_id: home });
    assert_eq!(assets_of(&fx), vec![updated]);

    // By name, case aside.
    let b = fx.id(home_cmd("baita", 1_000, day(2025, 6, 1), &half_each()));
    let a = fx.id(home_cmd(
        "Appartamento",
        1_000,
        day(2025, 6, 1),
        &half_each(),
    ));
    assert_eq!(
        assets_of(&fx)
            .iter()
            .map(|asset| asset.id)
            .collect::<Vec<_>>(),
        vec![a, b, home]
    );

    // Another vault sees none of them.
    let (elsewhere, _) = other_vault(&mut fx.core);
    assert!(fx.core.assets(elsewhere).unwrap().is_empty());

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(copy.assets(fx.vault).unwrap(), assets_of(&fx));
}

#[test]
#[ignore = "needs the asset commands"]
fn an_asset_command_is_refused_on_its_own_values_and_on_the_wrong_asset() {
    let mut fx = setup();
    let home = fx.id(home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each()));
    let archived = fx.id(home_cmd(
        "Vecchia",
        10_000_000,
        day(2020, 1, 1),
        &half_each(),
    ));
    fx.run(Command::ArchiveAsset { asset_id: archived });
    let (elsewhere, _) = other_vault(&mut fx.core);
    let foreign = run(
        &mut fx.core,
        elsewhere,
        home_cmd("Altrove", 1_000, day(2025, 6, 1), &half_each()),
    )
    .result_id
    .unwrap();
    let patch = |patch: AssetPatch| update_home(home, patch);
    let value = |value: i64| AssetPatch {
        value: Some(value),
        ..AssetPatch::default()
    };

    for (label, value) in [("zero", 0), ("sotto", -1), ("troppo", MAX_LOAN_AMOUNT + 1)] {
        refused(
            &mut fx,
            home_cmd(label, value, day(2025, 6, 1), &half_each()),
        );
    }
    refused(
        &mut fx,
        home_cmd("  ", 1_000, day(2025, 6, 1), &half_each()),
    );
    for bad in [
        patch(AssetPatch::default()),
        patch(value(0)),
        patch(value(-1)),
        patch(value(MAX_LOAN_AMOUNT + 1)),
        patch(AssetPatch {
            name: Some(" ".to_string()),
            ..AssetPatch::default()
        }),
        // One bad field refuses the whole patch.
        patch(AssetPatch {
            name: Some("Casa nuova".to_string()),
            value: Some(0),
            ..AssetPatch::default()
        }),
        // An archived asset is only restored.
        update_home(archived, value(1)),
        Command::ArchiveAsset { asset_id: archived },
        Command::RestoreAsset { asset_id: home },
    ] {
        refused(&mut fx, bad);
    }
    for missing in [Uuid::now_v7(), foreign] {
        for cmd in [
            update_home(missing, value(1)),
            Command::ArchiveAsset { asset_id: missing },
            Command::RestoreAsset { asset_id: missing },
        ] {
            assert!(
                matches!(refused(&mut fx, cmd), DomainError::NotFound(_)),
                "{missing}"
            );
        }
    }

    // The bounds themselves are taken, and so is a deed dated in the future.
    fx.run(patch(value(MAX_LOAN_AMOUNT)));
    fx.run(patch(value(1)));
    fx.run(home_cmd("Domani", 1, day(2099, 12, 31), &half_each()));
}

// ---------------------------------------------------------------------------
// Whose a loan is
// ---------------------------------------------------------------------------

/// Before anybody says whose it is, a loan is its author's, marked as not
/// set. A version 6 loan starts like this.
#[test]
fn a_loan_nobody_assigned_is_its_authors_and_marked_so() {
    let mut fx = setup();
    let loan = fx
        .run_as(
            "matteo",
            loan_cmd("Auto", plain_loan(1_000_000, 10, day(2026, 1, 31))),
        )
        .result_id
        .unwrap();
    assert_eq!(
        whose(&fx, loan),
        (owners(&[("matteo", 10_000)]), false, None)
    );
}

#[test]
#[ignore = "needs the asset commands"]
fn a_loan_is_its_homes_while_on_an_active_one_then_its_own_then_its_authors() {
    let mut fx = setup();
    let home = fx.id(home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each()));
    let loan = fx
        .run_as(
            "matteo",
            loan_cmd("Mutuo", plain_loan(20_000_000, 200, day(2026, 1, 31))),
        )
        .result_id
        .unwrap();
    let author = owners(&[("matteo", 10_000)]);
    let own = owners(&[("matteo", 7_000), ("elisa", 3_000)]);

    assert_eq!(fx.run(put_on(loan, Some(home))).result_id, None);
    assert_eq!(whose(&fx, loan), (half_each(), true, Some(home)));
    // On the same home again: nothing changes, nothing is refused.
    fx.run(put_on(loan, Some(home)));

    // Its own owners are taken while on the home, kept, and ignored.
    assert_eq!(fx.run(set_owners(loan, &own)).result_id, None);
    assert_eq!(whose(&fx, loan), (half_each(), true, Some(home)));

    // The home's owners change: the loan follows.
    let third = owners(&[("matteo", 3_333), ("elisa", 3_333), ("anna", 3_334)]);
    fx.run(update_home(
        home,
        AssetPatch {
            owners: Some(third.clone()),
            ..AssetPatch::default()
        },
    ));
    assert_eq!(whose(&fx, loan), (third.clone(), true, Some(home)));

    // An archived home counts nothing: the loan stays linked and is its
    // own owners' again, until the home is back.
    fx.run(Command::ArchiveAsset { asset_id: home });
    assert_eq!(whose(&fx, loan), (own.clone(), true, Some(home)));
    fx.run(Command::RestoreAsset { asset_id: home });
    assert_eq!(whose(&fx, loan), (third, true, Some(home)));

    // Off the home, twice: its own owners.
    fx.run(put_on(loan, None));
    fx.run(put_on(loan, None));
    assert_eq!(whose(&fx, loan), (own, true, None));

    // A loan nobody assigned falls back to its author, off and on an
    // archived home.
    let other = fx
        .run_as(
            "matteo",
            loan_cmd("Lavori", plain_loan(2_000_000, 20, day(2026, 1, 31))),
        )
        .result_id
        .unwrap();
    fx.run(put_on(other, Some(home)));
    assert!(whose(&fx, other).1);
    fx.run(Command::ArchiveAsset { asset_id: home });
    assert_eq!(whose(&fx, other), (author, false, Some(home)));

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(copy.loans(fx.vault).unwrap(), loans_of(&fx));
}

#[test]
#[ignore = "needs the asset commands"]
fn a_loan_goes_only_on_an_active_home_of_its_vault_and_only_while_active() {
    let mut fx = setup();
    let home = fx.id(home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each()));
    let gone = fx.id(home_cmd(
        "Vecchia",
        10_000_000,
        day(2020, 1, 1),
        &half_each(),
    ));
    fx.run(Command::ArchiveAsset { asset_id: gone });
    let loan = fx.id(loan_cmd(
        "Mutuo",
        plain_loan(20_000_000, 200, day(2026, 1, 31)),
    ));
    let closed = fx.id(loan_cmd(
        "Chiuso",
        plain_loan(1_000_000, 10, day(2026, 1, 31)),
    ));
    fx.run(Command::ArchiveLoan { loan_id: closed });
    let (elsewhere, _) = other_vault(&mut fx.core);
    let foreign_home = run(
        &mut fx.core,
        elsewhere,
        home_cmd("Altrove", 1_000, day(2025, 6, 1), &half_each()),
    )
    .result_id
    .unwrap();
    let foreign_loan = run(
        &mut fx.core,
        elsewhere,
        loan_cmd("Altro", plain_loan(1_000_000, 10, day(2026, 1, 31))),
    )
    .result_id
    .unwrap();

    for bad in [
        put_on(loan, Some(gone)),
        put_on(loan, Some(foreign_home)),
        put_on(loan, Some(Uuid::now_v7())),
        put_on(closed, Some(home)),
        put_on(closed, None),
        set_owners(closed, &half_each()),
    ] {
        refused(&mut fx, bad);
    }
    for missing in [Uuid::now_v7(), foreign_loan] {
        for cmd in [
            put_on(missing, Some(home)),
            set_owners(missing, &half_each()),
        ] {
            assert_eq!(
                refused(&mut fx, cmd),
                DomainError::NotFound("loan".to_string())
            );
        }
    }

    // Many loans on one home.
    let works = fx.id(loan_cmd(
        "Lavori",
        plain_loan(2_000_000, 20, day(2026, 1, 31)),
    ));
    fx.run(put_on(loan, Some(home)));
    fx.run(put_on(works, Some(home)));
    assert_eq!(whose(&fx, loan).2, Some(home));
    assert_eq!(whose(&fx, works).2, Some(home));
}

/// `SetLoanOwners` and `SetLoanAsset` in either order leave the same loan:
/// neither is refused because of the other, so a rebase that swaps them
/// changes nothing.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn owners_and_home_in_either_order_give_the_same_loan() {
    let own = owners(&[("matteo", 7_000), ("elisa", 3_000)]);
    let today = day(2026, 3, 31);
    let build = |owners_first: bool, then_off: bool| {
        let mut fx = setup();
        let home = fx.id(home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each()));
        let loan = fx.id(loan_cmd(
            "Mutuo",
            plain_loan(20_000_001, 200, day(2026, 1, 31)),
        ));
        if owners_first {
            fx.run(set_owners(loan, &own));
            fx.run(put_on(loan, Some(home)));
        } else {
            fx.run(put_on(loan, Some(home)));
            fx.run(set_owners(loan, &own));
        }
        if then_off {
            fx.run(put_on(loan, None));
        }
        let (owners, set, on) = whose(&fx, loan);
        let summary = check(&fx, today);
        let mut people: Vec<(String, WealthTotals)> = summary
            .people
            .iter()
            .map(|p| (p.person.clone(), p.totals))
            .collect();
        people.sort_by(|a, b| a.0.cmp(&b.0));
        (owners, set, on.is_some(), summary.household, people)
    };
    for then_off in [false, true] {
        let (a, b) = (build(true, then_off), build(false, then_off));
        assert_eq!(a, b);
        assert_eq!(a.0, if then_off { own.clone() } else { half_each() });
    }
}

// ---------------------------------------------------------------------------
// Net worth
// ---------------------------------------------------------------------------

/// The demo household: a home at 250.000 € owned half each, its mortgage,
/// matteo's car loan, a small loan in both names with an odd cent.
struct Household {
    fx: Fx,
    home: Uuid,
    mortgage: Uuid,
    car: Uuid,
    small: Uuid,
    conto: Uuid,
}

fn household() -> Household {
    let mut fx = setup();
    // Liquidity: matteo opens a wallet with 50.000,00 and earns 3.000,00;
    // elisa earns 10.000,00; matteo records 400,00 of expenses for elisa.
    let conto = fx
        .run_as("matteo", wallet_cmd("Conto", 5_000_000))
        .result_id
        .unwrap();
    fx.run_as("matteo", Command::Income(row(300_000, conto, None)));
    fx.run_as("elisa", Command::Income(row(1_000_000, conto, None)));
    fx.run_as(
        "matteo",
        Command::Expense(row(40_000, conto, Some("elisa"))),
    );

    let home = fx.id(home_cmd("Casa", 25_000_000, day(2025, 6, 1), &half_each()));
    // 200.000,00 in 200 installments of 1.000,00 from 2026-01-31.
    let mortgage = fx
        .run_as(
            "elisa",
            loan_cmd("Mutuo", plain_loan(20_000_000, 200, day(2026, 1, 31))),
        )
        .result_id
        .unwrap();
    fx.run(put_on(mortgage, Some(home)));
    // 12.000,00 in 12 installments of 1.000,00 from 2026-02-28, matteo's.
    let car = fx
        .run_as(
            "elisa",
            loan_cmd("Auto", plain_loan(1_200_000, 12, day(2026, 2, 28))),
        )
        .result_id
        .unwrap();
    fx.run(set_owners(car, &owners(&[("matteo", 10_000)])));
    // 1.000,01 due whole on 2027-01-31, half each.
    let small = fx
        .run_as(
            "matteo",
            loan_cmd("Prestito", plain_loan(100_001, 1, day(2027, 1, 31))),
        )
        .result_id
        .unwrap();
    fx.run(set_owners(small, &half_each()));
    Household {
        fx,
        home,
        mortgage,
        car,
        small,
        conto,
    }
}

#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn the_demo_household_on_a_day() {
    let h = household();
    // On 2026-03-31 three installments of the mortgage and two of the car
    // loan are due.
    let summary = check(&h.fx, day(2026, 3, 31));
    let liquidity = 5_000_000 + 300_000 + 1_000_000 - 40_000;
    let mortgage = 20_000_000 - 3 * 100_000;
    let car = 1_200_000 - 2 * 100_000;
    assert_eq!(
        summary.household,
        WealthTotals {
            liquidity,
            assets_value: 25_000_000,
            debt: mortgage + car + 100_001,
            house_debt: mortgage,
            other_debt: car + 100_001,
            net_worth: liquidity + 25_000_000 - mortgage - car - 100_001,
            liquid_net_worth: liquidity - car - 100_001,
        }
    );
    assert_eq!(
        summary.houses,
        vec![sparagne_core::HouseOverview {
            asset_id: h.home,
            value: 25_000_000,
            debt: mortgage,
            equity: 25_000_000 - mortgage,
            loan_ids: vec![h.mortgage],
        }]
    );

    // The odd cent of the small loan goes to elisa, first by name.
    let matteo = totals_of(&summary, "matteo");
    let elisa = totals_of(&summary, "elisa");
    assert_eq!(
        matteo,
        WealthTotals {
            liquidity: 5_300_000,
            assets_value: 12_500_000,
            debt: mortgage / 2 + car + 50_000,
            house_debt: mortgage / 2,
            other_debt: car + 50_000,
            net_worth: 5_300_000 + 12_500_000 - mortgage / 2 - car - 50_000,
            liquid_net_worth: 5_300_000 - car - 50_000,
        }
    );
    assert_eq!(
        elisa,
        WealthTotals {
            liquidity: 1_000_000 - 40_000,
            assets_value: 12_500_000,
            debt: mortgage / 2 + 50_001,
            house_debt: mortgage / 2,
            other_debt: 50_001,
            net_worth: 960_000 + 12_500_000 - mortgage / 2 - 50_001,
            liquid_net_worth: 960_000 - 50_001,
        }
    );
    let part = |person: &str, loan: Uuid| {
        summary
            .people
            .iter()
            .find(|p| p.person == person)
            .unwrap()
            .loans
            .iter()
            .find(|part| part.loan_id == loan)
            .cloned()
    };
    assert_eq!(
        part("elisa", h.small),
        Some(PersonLoanPart {
            loan_id: h.small,
            share_bp: 5_000,
            residual_part: 50_001,
            next_payment_part: Some(50_001),
        })
    );
    assert_eq!(
        part("matteo", h.mortgage),
        Some(PersonLoanPart {
            loan_id: h.mortgage,
            share_bp: 5_000,
            residual_part: mortgage / 2,
            next_payment_part: Some(50_000),
        })
    );
    assert_eq!(part("elisa", h.car), None);
    assert_eq!(
        part("matteo", h.car),
        Some(PersonLoanPart {
            loan_id: h.car,
            share_bp: 10_000,
            residual_part: car,
            next_payment_part: Some(100_000),
        })
    );

    let copy = replayed(&h.fx.core, h.fx.vault);
    assert_eq!(
        copy.wealth_summary(h.fx.vault, day(2026, 3, 31)).unwrap(),
        summary
    );
}

/// Who pays an installment only moves liquidity: the debt and the home stay
/// at the owners' shares.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn paying_an_installment_moves_only_the_payers_liquidity() {
    let mut h = household();
    let today = day(2026, 3, 31);
    let before = check(&h.fx, today);
    h.fx.run_as("elisa", Command::Expense(row(100_000, h.conto, None)));
    let after = check(&h.fx, today);
    let (m0, m1) = (totals_of(&before, "matteo"), totals_of(&after, "matteo"));
    let (e0, e1) = (totals_of(&before, "elisa"), totals_of(&after, "elisa"));
    assert_eq!(m0, m1);
    assert_eq!(
        e1,
        WealthTotals {
            liquidity: e0.liquidity - 100_000,
            net_worth: e0.net_worth - 100_000,
            liquid_net_worth: e0.liquid_net_worth - 100_000,
            ..e0
        }
    );
    assert_eq!(after.houses, before.houses);
}

/// A person's liquidity is their live rows on the active wallets: openings
/// and income, less expenses, plus refunds, for whom the row is for. A
/// voided row, a wallet transfer and an envelope move change nobody's.
#[test]
#[ignore = "needs wealth_summary"]
fn a_persons_liquidity_is_their_live_rows_on_the_active_wallets() {
    let mut fx = setup();
    let conto = fx
        .run_as("matteo", wallet_cmd("Conto", 100_000))
        .result_id
        .unwrap();
    let carta = fx
        .run_as("elisa", wallet_cmd("Carta", 20_000))
        .result_id
        .unwrap();
    fx.run_as("matteo", Command::Income(row(250_000, conto, None)));
    fx.run_as("matteo", Command::Income(row(30_000, carta, Some("elisa"))));
    fx.run_as("elisa", Command::Expense(row(70_000, conto, None)));
    fx.run_as("elisa", Command::Refund(row(5_000, conto, None)));
    fx.run_as("elisa", Command::Expense(row(1_000, carta, Some("matteo"))));
    let voided = fx
        .run_as("elisa", Command::Expense(row(99_999, conto, None)))
        .result_id
        .unwrap();
    fx.run_as(
        "matteo",
        Command::VoidTransaction {
            transaction_id: voided,
        },
    );
    fx.run_as(
        "elisa",
        Command::TransferWallet {
            amount: 40_000,
            from_wallet_id: conto,
            to_wallet_id: carta,
            note: None,
            occurred_at: at(T0 + 200),
        },
    );
    let vacanze = fx
        .run_as(
            "matteo",
            flow_cmd("Vacanze", sparagne_core::FlowMode::Unlimited, false, 10_000),
        )
        .result_id
        .unwrap();
    assert_eq!(flow_balance(&fx.core, fx.vault, vacanze), 10_000);

    let summary = check(&fx, day(2026, 3, 31));
    assert_eq!(
        totals_of(&summary, "matteo").liquidity,
        100_000 + 250_000 - 1_000
    );
    assert_eq!(
        totals_of(&summary, "elisa").liquidity,
        20_000 + 30_000 - 70_000 + 5_000
    );
    assert_eq!(summary.household.liquidity, 334_000);
    // With no home and no loan, every figure is the liquidity.
    for person in &summary.people {
        assert_eq!(
            person.totals,
            WealthTotals {
                liquidity: person.totals.liquidity,
                net_worth: person.totals.liquidity,
                liquid_net_worth: person.totals.liquidity,
                ..WealthTotals::default()
            }
        );
        assert!(person.houses.is_empty() && person.loans.is_empty());
    }
    // A person with only expenses is in the red, and still sums.
    fx.run_as("anna", Command::Expense(row(1, conto, None)));
    assert_eq!(
        totals_of(&check(&fx, day(2026, 3, 31)), "anna").liquidity,
        -1
    );
}

/// Money that left a wallet before it was archived is still somebody's:
/// the people sum to the active wallets whatever was moved between wallets.
#[test]
#[ignore = "needs wealth_summary"]
fn the_people_sum_to_the_wallets_after_money_left_an_archived_wallet() {
    let mut fx = setup();
    let conto = fx
        .run_as("matteo", wallet_cmd("Conto", 100_000))
        .result_id
        .unwrap();
    let vecchio = fx
        .run_as("elisa", wallet_cmd("Vecchio", 30_000))
        .result_id
        .unwrap();
    fx.run_as("elisa", Command::Expense(row(5_000, vecchio, None)));
    fx.run_as(
        "matteo",
        Command::TransferWallet {
            amount: 25_000,
            from_wallet_id: vecchio,
            to_wallet_id: conto,
            note: None,
            occurred_at: at(T0 + 200),
        },
    );
    fx.run_as("matteo", Command::ArchiveWallet { wallet_id: vecchio });
    let summary = check(&fx, day(2026, 3, 31));
    assert_eq!(summary.household.liquidity, 125_000);
}

/// An owner with no row of their own still has figures: their parts of the
/// homes and loans, on no liquidity.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn an_owner_without_rows_has_figures() {
    let mut fx = setup();
    let list = owners(&[("alice", 6_000), ("nonna", 4_000)]);
    let home = fx.id(home_cmd("Casa", 10_000_001, day(2025, 6, 1), &list));
    let loan = fx.id(loan_cmd(
        "Mutuo",
        plain_loan(4_000_001, 40, day(2030, 1, 31)),
    ));
    fx.run(put_on(loan, Some(home)));
    let summary = check(&fx, day(2026, 3, 31));
    // 0,6 and 0,4 of a cent: the cent goes to alice, the largest remainder,
    // on the value; on the debt too.
    assert_eq!(
        totals_of(&summary, "nonna"),
        WealthTotals {
            liquidity: 0,
            assets_value: 4_000_000,
            debt: 1_600_000,
            house_debt: 1_600_000,
            other_debt: 0,
            net_worth: 2_400_000,
            liquid_net_worth: 0,
        }
    );
    assert_eq!(totals_of(&summary, "alice").assets_value, 6_000_001);
    assert_eq!(totals_of(&summary, "alice").debt, 2_400_001);
}

/// The cent that does not divide goes to the largest remainder, and on a
/// tie to the person first by name in lowercase: not the first of the list,
/// not the first by code point. The order of the list never matters.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn the_odd_cent_goes_to_the_same_person_on_every_device() {
    let value_parts = |list: &[OwnerShare], value: i64| -> BTreeMap<String, i64> {
        let mut fx = setup();
        fx.run(home_cmd("Casa", value, day(2025, 6, 1), list));
        let summary = check(&fx, day(2026, 3, 31));
        summary
            .people
            .iter()
            .filter(|p| !p.houses.is_empty())
            .map(|p| (p.person.clone(), p.totals.assets_value))
            .collect()
    };
    let parts = |list: &[(&str, i64)]| -> BTreeMap<String, i64> {
        list.iter()
            .map(|(person, part)| ((*person).to_string(), *part))
            .collect()
    };
    // "Bea" sorts before "anna" by code point, after it in lowercase.
    for list in [
        owners(&[("Bea", 5_000), ("anna", 5_000)]),
        owners(&[("anna", 5_000), ("Bea", 5_000)]),
    ] {
        assert_eq!(value_parts(&list, 1), parts(&[("Bea", 0), ("anna", 1)]));
        assert_eq!(
            value_parts(&list, 25_000_001),
            parts(&[("Bea", 12_500_000), ("anna", 12_500_001)])
        );
    }
    // The largest remainder first, whatever the names.
    assert_eq!(
        value_parts(
            &owners(&[("anna", 3_333), ("bea", 3_333), ("zoe", 3_334)]),
            100
        ),
        parts(&[("anna", 33), ("bea", 33), ("zoe", 34)])
    );
    // Two cents left among three: the largest remainder, then the tie.
    assert_eq!(
        value_parts(
            &owners(&[("zoe", 3_334), ("bea", 3_333), ("anna", 3_333)]),
            2
        ),
        parts(&[("anna", 1), ("bea", 0), ("zoe", 1)])
    );
    assert_eq!(
        value_parts(
            &owners(&[
                ("carla", 2_500),
                ("bea", 2_500),
                ("dora", 2_500),
                ("anna", 2_500)
            ]),
            3
        ),
        parts(&[("anna", 1), ("bea", 1), ("carla", 1), ("dora", 0)])
    );
}

/// A home counts from its deed date on, not before; archived it counts
/// nothing and its loans become other debts; a home worth less than its
/// debt has a negative equity, shown as it is.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn a_home_counts_from_its_deed_date_while_active_even_underwater() {
    let mut h = household();
    let deed = day(2025, 6, 1);
    let before = check(&h.fx, day(2025, 5, 31));
    assert!(before.houses.is_empty());
    assert_eq!(before.household.assets_value, 0);
    // The mortgage is owed all the same, as a debt on no home, still split
    // as the home's owners.
    assert_eq!(before.household.house_debt, 0);
    assert_eq!(before.household.other_debt, before.household.debt);
    assert_eq!(totals_of(&before, "elisa").other_debt, 10_000_000 + 50_001);
    let on_the_day = check(&h.fx, deed);
    assert_eq!(on_the_day.houses.len(), 1);
    assert_eq!(on_the_day.household.house_debt, 20_000_000);

    // Underwater: worth 150.000 against 197.000 of debt.
    let today = day(2026, 3, 31);
    h.fx.run(update_home(
        h.home,
        AssetPatch {
            value: Some(15_000_000),
            ..AssetPatch::default()
        },
    ));
    let under = check(&h.fx, today);
    assert_eq!(under.houses[0].equity, 15_000_000 - 19_700_000);
    assert_eq!(
        under.household.net_worth,
        under.household.liquid_net_worth - 4_700_000
    );

    // Archived: no value, and the mortgage is elisa's, its author.
    h.fx.run(Command::ArchiveAsset { asset_id: h.home });
    let archived = check(&h.fx, today);
    assert!(archived.houses.is_empty());
    assert_eq!(archived.household.assets_value, 0);
    assert_eq!(archived.household.house_debt, 0);
    assert_eq!(archived.household.debt, under.household.debt);
    assert_eq!(
        archived.household.liquid_net_worth,
        archived.household.net_worth
    );
    assert_eq!(totals_of(&archived, "matteo").debt, 1_000_000 + 50_000);
    assert_eq!(totals_of(&archived, "elisa").debt, 19_700_000 + 50_001);

    // An archived loan counts nothing, on a home or not.
    h.fx.run(Command::RestoreAsset { asset_id: h.home });
    h.fx.run(Command::ArchiveLoan {
        loan_id: h.mortgage,
    });
    h.fx.run(Command::ArchiveLoan { loan_id: h.car });
    let cleared = check(&h.fx, today);
    assert_eq!(cleared.household.debt, 100_001);
    assert_eq!(cleared.houses[0].loan_ids, Vec::<Uuid>::new());
    assert_eq!(cleared.houses[0].equity, 15_000_000);
}

/// Two loans on one home: the home's debt is both, each person's part of it
/// is the sum of their parts of each loan.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn several_loans_on_a_home_add_up_loan_by_loan() {
    let mut fx = setup();
    let list = owners(&[("matteo", 3_333), ("elisa", 3_333), ("anna", 3_334)]);
    let home = fx.id(home_cmd("Casa", 30_000_000, day(2025, 6, 1), &list));
    let mut residuals = Vec::new();
    for (name, principal) in [
        ("Mutuo", 10_000_001),
        ("Lavori", 2_000_001),
        ("Tetto", 500_002),
    ] {
        let loan = fx.id(loan_cmd(name, plain_loan(principal, 1, day(2030, 1, 31))));
        fx.run(put_on(loan, Some(home)));
        residuals.push(principal);
    }
    let summary = check(&fx, day(2026, 3, 31));
    assert_eq!(summary.houses[0].debt, residuals.iter().sum::<i64>());
    assert_eq!(summary.houses[0].loan_ids.len(), 3);
    for person in ["matteo", "elisa", "anna"] {
        let expected: i64 = residuals.iter().map(|r| split(*r, &list)[person]).sum();
        assert_eq!(totals_of(&summary, person).house_debt, expected, "{person}");
    }
}

/// Generated vaults: people, wallets (one archived after being emptied),
/// rows, homes and loans in every state, on a generated day. The summary
/// adds up, and a replayed log gives the same one.
#[test]
#[ignore = "needs the asset commands and wealth_summary"]
fn generated_vaults_add_up() {
    let names = ["anna", "Bea", "carlo", "dora"];
    let mut rng = Gen::new(0xCA5A);
    for case in 0..60 {
        let mut fx = setup();
        let people = &names[..usize::try_from(rng.range(1, 4)).unwrap()];
        let mut wallets = vec![fx.wallet];
        for index in 0..rng.range(1, 3) {
            let author = *rng.pick(people);
            wallets.push(
                fx.run_as(
                    author,
                    wallet_cmd(&format!("Conto {index}"), rng.range(0, 5_000_000)),
                )
                .result_id
                .unwrap(),
            );
        }
        for _ in 0..rng.range(5, 30) {
            let author = *rng.pick(people);
            let person = rng.chance(30).then(|| *rng.pick(people));
            let wallet = *rng.pick(&wallets);
            let amount = rng.range(1, 400_000);
            let cmd = match rng.range(0, 9) {
                0..=3 => Command::Income(row(amount, wallet, person)),
                4..=7 => Command::Expense(row(amount, wallet, person)),
                8 => Command::Refund(row(amount, wallet, person)),
                _ => {
                    let to = *rng.pick(&wallets);
                    if to == wallet {
                        continue;
                    }
                    Command::TransferWallet {
                        amount,
                        from_wallet_id: wallet,
                        to_wallet_id: to,
                        note: None,
                        occurred_at: at(T0 + 300),
                    }
                }
            };
            let made = fx.run_as(author, cmd).result_id.unwrap();
            if rng.chance(10) {
                fx.run_as(
                    author,
                    Command::VoidTransaction {
                        transaction_id: made,
                    },
                );
            }
        }
        if rng.chance(50) {
            // Empty the last wallet into the first, then archive it.
            let last = *wallets.last().unwrap();
            let balance = wallet_balance(&fx.core, fx.vault, last);
            if balance != 0 {
                let (from, to) = if balance > 0 {
                    (last, wallets[0])
                } else {
                    (wallets[0], last)
                };
                fx.run_as(
                    rng.pick(people),
                    Command::TransferWallet {
                        amount: balance.abs(),
                        from_wallet_id: from,
                        to_wallet_id: to,
                        note: None,
                        occurred_at: at(T0 + 400),
                    },
                );
            }
            fx.run(Command::ArchiveWallet { wallet_id: last });
        }

        let mut homes = Vec::new();
        for index in 0..rng.range(0, 3) {
            let list = generated_owners(&mut rng, people);
            homes.push(fx.id(home_cmd(
                &format!("Casa {index}"),
                rng.range(1, 60_000_000),
                rng.date(day(2025, 1, 1), 1_000),
                &list,
            )));
        }
        let mut loans = Vec::new();
        for index in 0..rng.range(0, 5) {
            let terms = LoanTerms {
                installment_fee: rng.range(0, 300),
                ..loan_terms(
                    rng.range(1, 30_000_000),
                    u32_of(rng.range(0, 80_000)),
                    u32_of(rng.range(1, 120)),
                    rng.date(day(2025, 1, 1), 900),
                )
            };
            let loan = fx
                .run_as(
                    rng.pick(people),
                    loan_cmd(&format!("Prestito {index}"), terms),
                )
                .result_id
                .unwrap();
            if rng.chance(50) {
                let list = generated_owners(&mut rng, people);
                fx.run(set_owners(loan, &list));
            }
            if !homes.is_empty() && rng.chance(60) {
                fx.run(put_on(loan, Some(*rng.pick(&homes))));
            }
            if terms.months > 2 && rng.chance(30) {
                fx.run(event_cmd(
                    loan,
                    prepayment(
                        terms.first_due,
                        rng.range(1, terms.principal),
                        PrepaymentMode::Lower,
                    ),
                ));
            }
            loans.push(loan);
        }
        for home in &homes {
            if rng.chance(25) {
                fx.run(Command::ArchiveAsset { asset_id: *home });
            }
        }
        for loan in &loans {
            if rng.chance(20) {
                fx.run(Command::ArchiveLoan { loan_id: *loan });
            }
        }

        let copy = replayed(&fx.core, fx.vault);
        for _ in 0..3 {
            let today = rng.date(day(2024, 12, 1), 1_500);
            let summary = check(&fx, today);
            assert_eq!(
                copy.wealth_summary(fx.vault, today).unwrap(),
                summary,
                "case {case} on {today}"
            );
        }
    }
}

/// The split used above never loses or makes a cent, and gives the same
/// parts whatever the order of the owners.
#[test]
fn the_reference_split_is_exact_and_ignores_the_order_of_the_list() {
    let names = ["anna", "Bea", "carlo", "dora", "elena"];
    let mut rng = Gen::new(42);
    for _ in 0..2_000 {
        let mut list = generated_owners(&mut rng, &names);
        let amount = if rng.chance(30) {
            rng.range(0, 20)
        } else {
            rng.range(0, MAX_LOAN_AMOUNT)
        };
        let parts = split(amount, &list);
        assert_eq!(parts.len(), list.len());
        assert_eq!(parts.values().sum::<i64>(), amount);
        for owner in &list {
            let exact = i128::from(amount) * i128::from(owner.share_bp);
            let floor = i64::try_from(exact / 10_000).unwrap();
            let part = parts[&owner.person];
            assert!(part == floor || (part == floor + 1 && exact % 10_000 != 0));
        }
        rng.shuffle(&mut list);
        assert_eq!(split(amount, &list), parts);
    }
}
