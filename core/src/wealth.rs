//! Net worth on a day: the wallets, the homes at their deed price and the
//! loans' residual debt, the investments at their latest price, for the household and for each person at their
//! owner shares. Every split is by largest remainder in `i128`, so each
//! person's figures sum exactly to the household's on every device.

use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap};

use jiff::civil::Date;
use rusqlite::params;
use uuid::Uuid;

use crate::{
    Core, Result,
    asset::OwnerShare,
    store::{json_column, parse_column, query_all},
    when,
};

/// One set of figures, minor units.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct WealthTotals {
    /// The active wallets' balances (a person's: their rows on them).
    pub liquidity: i64,
    /// The deed prices of the homes counted on the day.
    pub assets_value: i64,
    /// The residual of every active loan.
    pub debt: i64,
    /// The part of `debt` on loans linked to a counted home.
    pub house_debt: i64,
    /// `debt − house_debt`.
    pub other_debt: i64,
    /// `liquidity + assets_value + investments − debt`.
    pub net_worth: i64,
    /// `liquidity − other_debt`; `net_worth` is it plus every home's equity
    /// and the investments.
    pub liquid_net_worth: i64,
    /// The active holdings at their latest price; one without a price is
    /// left out.
    #[uniffi(default = 0)]
    pub investments: i64,
    /// What was paid for the holdings in `investments` whose cost is known.
    #[uniffi(default = 0)]
    pub invested: i64,
    /// The value of those same holdings less `invested`.
    #[uniffi(default = 0)]
    pub investment_gain: i64,
}

/// A home counted on the day, whole.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HouseOverview {
    pub asset_id: Uuid,
    pub value: i64,
    /// The residual of the active loans linked to it.
    pub debt: i64,
    /// `value − debt`, negative when underwater.
    pub equity: i64,
    pub loan_ids: Vec<Uuid>,
}

/// One person's part of a home, at their owner share.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonPart {
    pub asset_id: Uuid,
    pub share_bp: u32,
    pub value_part: i64,
    pub debt_part: i64,
    pub equity_part: i64,
}

/// One person's part of a loan, at the loan's effective owner share.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonLoanPart {
    pub loan_id: Uuid,
    pub share_bp: u32,
    pub residual_part: i64,
    pub next_payment_part: Option<i64>,
}

/// One person's part of a holding with a price, at their owner share.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonHoldingPart {
    pub holding_id: Uuid,
    pub share_bp: u32,
    pub value_part: i64,
    /// `None` when the cost is unknown.
    pub invested_part: Option<i64>,
}

/// One person's figures.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonWealth {
    pub person: String,
    pub totals: WealthTotals,
    pub houses: Vec<PersonPart>,
    pub loans: Vec<PersonLoanPart>,
    #[uniffi(default = [])]
    pub holdings: Vec<PersonHoldingPart>,
}

/// The Patrimonio tab's figures on a day.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WealthSummary {
    pub household: WealthTotals,
    pub people: Vec<PersonWealth>,
    pub houses: Vec<HouseOverview>,
}

impl Core {
    /// The household's and each person's net worth on `today`, which comes
    /// from the caller (system timezone): the core never guesses one.
    ///
    /// - Liquidity is the active wallets' balances; a person's is the sum of
    ///   the wallet legs of their live rows (`transactions.person`) on active
    ///   wallets, transfers included, so the persons sum to the household.
    /// - A home counts when it is active and its deed date is on or before
    ///   `today`, at its deed price, split by its owners.
    /// - Debt is the residual on `today` of every active loan
    ///   ([`Core::loan_overview`]). A loan on an active home is split by the
    ///   home's owners, any other by its own ([`crate::loan::LoanView`]'s
    ///   `owners`); its residual is `house_debt` when the home counts,
    ///   `other_debt` otherwise (a home archived or not bought yet).
    /// - A person's part of a home's debt is the sum of their parts of its
    ///   loans, so their equity is their value part less exactly that.
    ///
    /// - A holding counts when it is active and has a price, at the latest
    ///   day's; its value and its cost are split by its owners.
    ///
    /// `people` lists every person with live rows and every owner of a
    /// counted home, an active loan or a counted holding, by name (case aside), then as
    /// written; `houses`, and each person's, by name (case aside), then id;
    /// each person's `loans` in [`Core::loan_overview`]'s order.
    pub fn wealth_summary(&self, vault_id: Uuid, today: Date) -> Result<WealthSummary> {
        let liquidity: i64 = self.conn.query_row(
            "SELECT COALESCE(SUM(balance), 0) FROM wallets WHERE vault_id = ?1 AND archived = 0",
            params![vault_id],
            |r| r.get(0),
        )?;
        let mut people: BTreeMap<String, Acc> = BTreeMap::new();
        for (person, amount) in person_liquidity(&self.conn, vault_id)? {
            people.entry(person).or_default().liquidity += amount;
        }
        for person in self.people(vault_id)? {
            people.entry(person).or_default();
        }

        let homes = read_homes(&self.conn, vault_id)?;
        let active: HashMap<Uuid, &Home> = homes
            .iter()
            .filter(|home| !home.archived)
            .map(|home| (home.id, home))
            .collect();
        let mut houses = count_homes(&homes, today, &mut people);

        let loans: HashMap<Uuid, _> = self
            .loans(vault_id)?
            .into_iter()
            .map(|loan| (loan.id, loan))
            .collect();
        let mut debt = 0_i64;
        let mut house_debt = 0_i64;
        for overview in self.loan_overview(vault_id, today)? {
            let Some(loan) = loans.get(&overview.loan_id) else {
                continue;
            };
            let home = loan.asset_id.and_then(|id| active.get(&id).copied());
            let owners = merged(home.map_or(&loan.owners, |home| &home.owners));
            let house = loan
                .asset_id
                .and_then(|id| houses.iter_mut().find(|house| house.asset_id == id));
            debt += overview.residual;
            let on_counted = house.is_some();
            if let Some(house) = house {
                house_debt += overview.residual;
                house.debt += overview.residual;
                house.loan_ids.push(loan.id);
            }
            let residuals = split(overview.residual, &owners);
            let nexts = overview.next_payment.map(|next| split(next, &owners));
            for (index, owner) in owners.iter().enumerate() {
                let residual_part = residuals[index];
                let acc = people.entry(owner.person.clone()).or_default();
                acc.debt += residual_part;
                if on_counted {
                    acc.house_debt += residual_part;
                    if let Some(part) = acc
                        .houses
                        .iter_mut()
                        .find(|part| Some(part.asset_id) == loan.asset_id)
                    {
                        part.debt_part += residual_part;
                    }
                }
                acc.loans.push(PersonLoanPart {
                    loan_id: loan.id,
                    share_bp: owner.share_bp,
                    residual_part,
                    next_payment_part: nexts.as_ref().map(|parts| parts[index]),
                });
            }
        }
        for house in &mut houses {
            house.equity = house.value - house.debt;
        }

        let mut household = Acc {
            liquidity,
            assets_value: houses.iter().map(|house| house.value).sum(),
            debt,
            house_debt,
            ..Acc::default()
        };
        for holding in self.holdings(vault_id)? {
            let Some(value) = holding.value.filter(|_| !holding.archived) else {
                continue;
            };
            let invested = holding.details.invested;
            household.add_holding(value, invested);
            let owners = merged(&holding.owners);
            let costs = invested.map(|invested| split(invested, &owners));
            for (index, value_part) in split(value, &owners).into_iter().enumerate() {
                let owner = &owners[index];
                let invested_part = costs.as_ref().map(|parts| parts[index]);
                let acc = people.entry(owner.person.clone()).or_default();
                acc.add_holding(value_part, invested_part);
                acc.holdings.push(PersonHoldingPart {
                    holding_id: holding.id,
                    share_bp: owner.share_bp,
                    value_part,
                    invested_part,
                });
            }
        }

        Ok(WealthSummary {
            household: household.totals(),
            people: people_by_name(people),
            houses,
        })
    }
}

/// One person's figures while they are summed up.
#[derive(Default)]
struct Acc {
    liquidity: i64,
    assets_value: i64,
    debt: i64,
    house_debt: i64,
    houses: Vec<PersonPart>,
    loans: Vec<PersonLoanPart>,
    investments: i64,
    invested: i64,
    investment_gain: i64,
    holdings: Vec<PersonHoldingPart>,
}

impl Acc {
    fn add_holding(&mut self, value: i64, invested: Option<i64>) {
        self.investments += value;
        if let Some(invested) = invested {
            self.invested += invested;
            self.investment_gain += value - invested;
        }
    }

    fn totals(&self) -> WealthTotals {
        let other_debt = self.debt - self.house_debt;
        WealthTotals {
            liquidity: self.liquidity,
            assets_value: self.assets_value,
            debt: self.debt,
            house_debt: self.house_debt,
            other_debt,
            net_worth: self.liquidity + self.assets_value + self.investments - self.debt,
            liquid_net_worth: self.liquidity - other_debt,
            investments: self.investments,
            invested: self.invested,
            investment_gain: self.investment_gain,
        }
    }
}

/// The homes that count on `today`, their debt still to add, each split
/// among its owners in `people`.
fn count_homes(
    homes: &[Home],
    today: Date,
    people: &mut BTreeMap<String, Acc>,
) -> Vec<HouseOverview> {
    let mut houses: Vec<HouseOverview> = Vec::new();
    for home in homes.iter().filter(|home| home.counts_on(today)) {
        houses.push(HouseOverview {
            asset_id: home.id,
            value: home.value,
            debt: 0,
            equity: 0,
            loan_ids: Vec::new(),
        });
        for (owner, part) in home.owners.iter().zip(split(home.value, &home.owners)) {
            let acc = people.entry(owner.person.clone()).or_default();
            acc.assets_value += part;
            acc.houses.push(PersonPart {
                asset_id: home.id,
                share_bp: owner.share_bp,
                value_part: part,
                debt_part: 0,
                equity_part: 0,
            });
        }
    }
    houses
}

/// Each person's figures once every home and loan is in, by name (case
/// aside), then as written.
fn people_by_name(people: BTreeMap<String, Acc>) -> Vec<PersonWealth> {
    // Each person's homes were pushed in the homes' order.
    let mut people: Vec<PersonWealth> = people
        .into_iter()
        .map(|(person, mut acc)| {
            for part in &mut acc.houses {
                part.equity_part = part.value_part - part.debt_part;
            }
            PersonWealth {
                person,
                totals: acc.totals(),
                houses: acc.houses,
                loans: acc.loans,
                holdings: acc.holdings,
            }
        })
        .collect();
    people.sort_by_cached_key(|p| (p.person.to_lowercase(), p.person.clone()));
    people
}

/// A home as the summary reads it from `assets`.
struct Home {
    id: Uuid,
    value: i64,
    acquired_on: Date,
    owners: Vec<OwnerShare>,
    archived: bool,
}

impl Home {
    fn counts_on(&self, today: Date) -> bool {
        !self.archived && self.acquired_on <= today
    }
}

/// The vault's homes, archived included, by name (case aside), then id,
/// each owner named once.
fn read_homes(conn: &rusqlite::Connection, vault_id: Uuid) -> Result<Vec<Home>> {
    query_all(
        conn,
        "SELECT id, value, acquired_on, owners, archived_at FROM assets
         WHERE vault_id = ?1 AND kind = 'home'
         ORDER BY lower(name), id",
        params![vault_id],
        |r| {
            let owners: Vec<OwnerShare> = json_column(r, 3)?;
            Ok(Home {
                id: r.get(0)?,
                value: r.get(1)?,
                acquired_on: parse_column(r, 2, when::parse_date)?,
                owners: merged(&owners),
                archived: r.get::<_, Option<i64>>(4)?.is_some(),
            })
        },
    )
}

/// Each person's wallet money: the signed wallet legs of their live rows on
/// active wallets. Transfers between two active wallets net to zero; legs on
/// an archived wallet are out, as its balance is out of the household's.
fn person_liquidity(conn: &rusqlite::Connection, vault_id: Uuid) -> Result<Vec<(String, i64)>> {
    query_all(
        conn,
        "SELECT t.person, SUM(l.amount)
         FROM transactions t
         JOIN legs l ON l.transaction_id = t.id AND l.target_kind = 'wallet'
         JOIN wallets w ON w.id = l.target_id
         WHERE t.vault_id = ?1 AND t.voided_at IS NULL AND w.archived = 0
         GROUP BY t.person",
        params![vault_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
}

/// `owners` with each person named once, their shares summed, in the order
/// they first appear. Commands keep the list valid; this only makes the
/// split safe on a list a rename merged badly.
fn merged(owners: &[OwnerShare]) -> Vec<OwnerShare> {
    let mut out: Vec<OwnerShare> = Vec::with_capacity(owners.len());
    for owner in owners {
        match out.iter_mut().find(|o| o.person == owner.person) {
            Some(existing) => existing.share_bp = existing.share_bp.saturating_add(owner.share_bp),
            None => out.push(owner.clone()),
        }
    }
    out
}

/// `amount` split by the owners' shares, one part per owner in their order,
/// the parts summing exactly to `amount`. Each part is the floor of
/// `amount × share / total` (`total` is the shares' sum, 10.000 for a valid
/// list); the cents left go one each to the largest remainders, ties to the
/// person that sorts first (case aside, then as written), so every device
/// gets the same cents. Weights are all equal when the shares sum to 0.
pub(crate) fn split(amount: i64, owners: &[OwnerShare]) -> Vec<i64> {
    if owners.is_empty() {
        return Vec::new();
    }
    let mut weights: Vec<i128> = owners.iter().map(|o| i128::from(o.share_bp)).collect();
    let mut total: i128 = weights.iter().sum();
    if total == 0 {
        weights.fill(1);
        total = i128::try_from(weights.len()).unwrap_or(i128::MAX);
    }
    let amount = i128::from(amount);
    let mut parts: Vec<i128> = Vec::with_capacity(owners.len());
    let mut remainders: Vec<i128> = Vec::with_capacity(owners.len());
    for weight in &weights {
        let product = amount * weight;
        parts.push(product.div_euclid(total));
        remainders.push(product.rem_euclid(total));
    }
    let left = amount - parts.iter().sum::<i128>();
    let mut order: Vec<usize> = (0..owners.len()).collect();
    order.sort_by_cached_key(|&index| {
        let person = &owners[index].person;
        (Reverse(remainders[index]), person.to_lowercase(), person)
    });
    for &index in order.iter().take(usize::try_from(left).unwrap_or(0)) {
        parts[index] += 1;
    }
    parts
        .into_iter()
        .map(|part| i64::try_from(part).unwrap_or(if part < 0 { i64::MIN } else { i64::MAX }))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn owners(list: &[(&str, u32)]) -> Vec<OwnerShare> {
        list.iter()
            .map(|(person, share_bp)| OwnerShare {
                person: (*person).to_string(),
                share_bp: *share_bp,
            })
            .collect()
    }

    #[test]
    fn a_split_sums_to_the_whole_and_gives_the_cents_to_the_largest_remainders() {
        assert_eq!(
            split(100_001, &owners(&[("matteo", 5_000), ("elisa", 5_000)])),
            vec![50_000, 50_001]
        );
        assert_eq!(
            split(100, &owners(&[("a", 3_333), ("b", 3_333), ("c", 3_334)])),
            vec![33, 33, 34]
        );
        assert_eq!(split(7, &owners(&[("b", 7_000), ("a", 3_000)])), vec![5, 2]);
        assert_eq!(split(0, &owners(&[("a", 5_000), ("b", 5_000)])), vec![0, 0]);
        assert_eq!(
            split(-3, &owners(&[("a", 5_000), ("b", 5_000)])),
            vec![-1, -2]
        );
        assert_eq!(split(10, &owners(&[("a", 0), ("b", 0)])), vec![5, 5]);
        assert!(split(10, &[]).is_empty());
    }

    #[test]
    fn ties_go_to_the_person_that_sorts_first_case_aside() {
        assert_eq!(
            split(1, &owners(&[("Zoe", 5_000), ("anna", 5_000)])),
            vec![0, 1]
        );
        assert_eq!(
            split(1, &owners(&[("anna", 5_000), ("Zoe", 5_000)])),
            vec![1, 0]
        );
    }

    #[test]
    fn a_person_named_twice_is_merged() {
        assert_eq!(
            merged(&owners(&[("a", 3_000), ("b", 5_000), ("a", 2_000)])),
            owners(&[("a", 5_000), ("b", 5_000)])
        );
    }
}
