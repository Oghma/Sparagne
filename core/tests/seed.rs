//! The `seed` example still writes the vault its documentation describes,
//! whichever month its year ends with.

#![allow(clippy::unwrap_used, clippy::expect_used)]
// `common` and the example each bring in the generator.
#![allow(clippy::duplicate_mod)]

mod common;
#[path = "../examples/seed.rs"]
#[allow(dead_code)]
mod example;

use common::{TempDb, day, noon, replayed};
use sparagne_core::Core;

#[test]
fn the_seed_example_writes_the_vault_it_describes() {
    for today in [
        day(2026, 12, 31),
        day(2027, 3, 1),
        day(2027, 6, 15),
        day(2027, 10, 3),
    ] {
        let db = TempDb::new("seed");
        example::seed_vault(db.path().to_str().unwrap(), noon(today));

        let core = Core::open(db.path()).unwrap();
        let vaults = core.vaults().unwrap();
        assert_eq!(vaults.len(), 1, "{today}");
        let vault = vaults[0].id;
        let snapshot = core.snapshot(vault).unwrap();
        assert_eq!(snapshot.wallets.len(), 2, "{today}");
        // Unallocated and the five envelopes.
        assert_eq!(snapshot.flows.len(), 6, "{today}");
        // The gym's was archived.
        assert_eq!(core.list_recurring(vault, true).unwrap().len(), 7);
        assert_eq!(core.list_recurring(vault, false).unwrap().len(), 6);
        assert_eq!(core.assets(vault).unwrap().len(), 1, "{today}");
        assert_eq!(core.loans(vault).unwrap().len(), 3, "{today}");
        assert_eq!(core.holdings(vault).unwrap().len(), 2, "{today}");
        let plans = core.holding_installments(vault, today).unwrap();
        assert_eq!(plans.len(), 1, "{today}");
        assert_eq!(plans[0].due.len(), 1, "{today}");
        // Five periods, this month's not decided yet.
        assert!(core.allocation_plan(vault).unwrap().is_some(), "{today}");
        assert_eq!(core.allocation_runs(vault, 100).unwrap().len(), 4);
        replayed(&core, vault);
    }
}
