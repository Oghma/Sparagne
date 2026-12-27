//! `DeleteLoan`, `DeleteAsset` and `ClearLoanOwners`: each takes its forward
//! command back exactly, table by table, or it is refused and changes
//! nothing, so nothing is ever left pointing at what went.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{
    sync::{exec, sync, vault_of},
    *,
};
use sparagne_core::{
    AssetKind, Command, CommandEnvelope, Core, Currency, DomainError, OwnerShare,
    loan::{LoanPayer, PayerPart, PrepaymentMode},
};
use uuid::Uuid;

/// A vault on file, whose tables can be compared.
fn on_file() -> (TempDb, Fx) {
    let db = TempDb::new("wealth-undo");
    let mut core = Core::open(db.path()).unwrap();
    let vault = core
        .execute(CommandEnvelope::create_vault(
            "alice",
            "Main",
            Currency::Eur,
        ))
        .unwrap()
        .command_id;
    let unallocated = core.snapshot(vault).unwrap().unallocated_flow_id;
    let wallet = run(&mut core, vault, wallet_cmd("Cash", 0))
        .result_id
        .unwrap();
    let fx = Fx {
        core,
        vault,
        wallet,
        unallocated,
    };
    (db, fx)
}

fn loan() -> Command {
    loan_cmd("Mutuo", loan_terms(600_000, 60_000, 24, day(2026, 1, 1)))
}

fn home() -> Command {
    Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: "Casa".to_string(),
        note: None,
        value: 20_000_000,
        acquired_on: day(2026, 1, 1),
        owners: halves(),
    }
}

fn halves() -> Vec<OwnerShare> {
    owners(&[("alice", 5_000), ("bob", 5_000)])
}

fn repayment(loan_id: Uuid) -> Command {
    event_cmd(
        loan_id,
        prepayment(day(2026, 3, 10), 10_000, PrepaymentMode::Lower),
    )
}

fn payers(loan_id: Uuid, list: &[Uuid]) -> Command {
    Command::SetLoanPayers {
        loan_id,
        payers: list
            .iter()
            .map(|&recurring_id| LoanPayer {
                recurring_id,
                part: PayerPart::Rest,
            })
            .collect(),
    }
}

fn put_on(loan_id: Uuid, asset_id: Option<Uuid>) -> Command {
    Command::SetLoanAsset { loan_id, asset_id }
}

fn set_owners(loan_id: Uuid) -> Command {
    Command::SetLoanOwners {
        loan_id,
        owners: halves(),
    }
}

fn delete_loan(loan_id: Uuid) -> Command {
    Command::DeleteLoan { loan_id }
}

fn delete_asset(asset_id: Uuid) -> Command {
    Command::DeleteAsset { asset_id }
}

fn invalid(message: &str) -> DomainError {
    DomainError::InvalidCommand(message.to_string())
}

/// The log rebuilds the same loans and homes.
fn rebuilds(fx: &Fx) {
    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(
        copy.loans(fx.vault).unwrap(),
        fx.core.loans(fx.vault).unwrap()
    );
    assert_eq!(
        copy.assets(fx.vault).unwrap(),
        fx.core.assets(fx.vault).unwrap()
    );
}

#[test]
fn a_loan_just_made_goes_without_a_trace() {
    let (db, mut fx) = on_file();
    let template = fx.id(rent_cmd());
    let casa = fx.id(home());
    fx.id(loan_cmd(
        "Auto",
        loan_terms(100_000, 0, 10, day(2026, 1, 1)),
    ));
    let before = tables(&db);

    // Bare, then with all a new loan comes with: its home, owners and payers.
    let bare = fx.id(loan());
    fx.run(delete_loan(bare));
    assert_eq!(tables(&db), before);

    let full = fx.id(loan());
    fx.run(put_on(full, Some(casa)));
    fx.run(set_owners(full));
    fx.run(payers(full, &[template]));
    fx.run(payers(full, &[]));
    fx.run(delete_loan(full));
    assert_eq!(tables(&db), before);
    rebuilds(&fx);

    assert_eq!(
        refused(&mut fx, delete_loan(full)).to_string(),
        "loan not found"
    );
    // The template is free for another loan.
    let next = fx.id(loan());
    fx.run(payers(next, &[template]));
}

#[test]
fn a_loan_with_something_on_it_stays() {
    let (_db, mut fx) = on_file();
    let template = fx.id(rent_cmd());
    let id = fx.id(loan());

    fx.run(payers(id, &[template]));
    assert_eq!(
        refused(&mut fx, delete_loan(id)),
        invalid("the loan has payers")
    );
    fx.run(payers(id, &[]));

    let event = fx.id(repayment(id));
    assert_eq!(
        refused(&mut fx, delete_loan(id)),
        invalid("the loan has events")
    );
    fx.run(Command::RemoveLoanEvent {
        loan_id: id,
        event_id: event,
    });

    fx.run(Command::ArchiveLoan { loan_id: id });
    assert_eq!(
        refused(&mut fx, delete_loan(id)),
        invalid("loan is archived")
    );
    fx.run(Command::RestoreLoan { loan_id: id });
    fx.run(delete_loan(id));
    assert!(loans_of(&fx).is_empty());
}

#[test]
fn a_home_goes_only_with_no_loan_on_it() {
    let (db, mut fx) = on_file();
    let id = fx.id(loan());
    let before = tables(&db);

    let casa = fx.id(home());
    fx.run(put_on(id, Some(casa)));
    assert_eq!(
        refused(&mut fx, delete_asset(casa)),
        invalid("a loan is on the asset")
    );
    // An archived loan is still on it.
    fx.run(Command::ArchiveLoan { loan_id: id });
    assert_eq!(
        refused(&mut fx, delete_asset(casa)),
        invalid("a loan is on the asset")
    );
    fx.run(Command::RestoreLoan { loan_id: id });
    fx.run(put_on(id, None));
    fx.run(Command::ArchiveAsset { asset_id: casa });
    assert_eq!(
        refused(&mut fx, delete_asset(casa)),
        invalid("asset is archived")
    );
    fx.run(Command::RestoreAsset { asset_id: casa });
    fx.run(delete_asset(casa));
    assert_eq!(tables(&db), before);
    rebuilds(&fx);
    assert_eq!(
        refused(&mut fx, delete_asset(casa)).to_string(),
        "asset not found"
    );
}

#[test]
fn a_loans_first_owners_are_taken_back() {
    let (db, mut fx) = on_file();
    let id = fx.id(loan());
    let before = tables(&db);

    fx.run(set_owners(id));
    assert!(loans_of(&fx)[0].owners_set);
    fx.run(Command::ClearLoanOwners { loan_id: id });
    assert_eq!(tables(&db), before);
    // Nothing to clear: accepted, like unlinking a loan with no payers.
    fx.run(Command::ClearLoanOwners { loan_id: id });
    assert_eq!(tables(&db), before);
    rebuilds(&fx);

    fx.run(Command::ArchiveLoan { loan_id: id });
    assert_eq!(
        refused(&mut fx, Command::ClearLoanOwners { loan_id: id }),
        invalid("loan is archived")
    );
}

#[test]
fn another_vaults_loans_and_homes_are_out_of_reach() {
    let mut fx = setup();
    let other = create_vault(&mut fx.core, "alice", "Other");
    let there = |fx: &mut Fx, command| run(&mut fx.core, other, command).result_id.unwrap();
    let (foreign_loan, foreign_home) = (there(&mut fx, loan()), there(&mut fx, home()));
    for (command, what) in [
        (delete_loan(foreign_loan), "loan not found"),
        (
            Command::ClearLoanOwners {
                loan_id: foreign_loan,
            },
            "loan not found",
        ),
        (delete_asset(foreign_home), "asset not found"),
    ] {
        assert_eq!(refused(&mut fx, command).to_string(), what);
    }
    assert_eq!(fx.core.loans(other).unwrap().len(), 1);
    assert_eq!(fx.core.assets(other).unwrap().len(), 1);
}

/// Two devices and the server hold the same loans and homes.
fn converged(cores: [&Core; 3], vault: Uuid) {
    let of = |core: &Core| (core.loans(vault).unwrap(), core.assets(vault).unwrap());
    assert_eq!(of(cores[0]), of(cores[1]));
    assert_eq!(of(cores[0]), of(cores[2]));
}

/// What one member takes back while the other builds on it: whichever
/// reaches the server first wins, the other is refused, and all agree.
#[test]
fn a_delete_and_an_addition_that_cross_leave_every_device_alike() {
    for delete_first in [true, false] {
        let (mut alice, vault) = vault_of("alice", "Casa");
        let mut bob = Core::open_in_memory().unwrap();
        let mut server = Core::open_in_memory().unwrap();
        let mutuo = exec(&mut alice, vault, "alice", loan());
        let auto = exec(&mut alice, vault, "alice", loan());
        let casa = exec(&mut alice, vault, "alice", home());
        sync(&mut alice, &mut server, vault);
        sync(&mut bob, &mut server, vault);
        converged([&alice, &bob, &server], vault);

        exec(&mut alice, vault, "alice", delete_loan(mutuo));
        exec(&mut alice, vault, "alice", delete_asset(casa));
        exec(&mut bob, vault, "bob", repayment(mutuo));
        exec(&mut bob, vault, "bob", put_on(auto, Some(casa)));
        if delete_first {
            sync(&mut alice, &mut server, vault);
            sync(&mut bob, &mut server, vault);
        } else {
            sync(&mut bob, &mut server, vault);
            sync(&mut alice, &mut server, vault);
        }
        sync(&mut alice, &mut server, vault);
        sync(&mut bob, &mut server, vault);

        converged([&alice, &bob, &server], vault);
        let loser = if delete_first { &bob } else { &alice };
        assert_eq!(loser.rejected_commands(vault).unwrap().len(), 2);
        let left = if delete_first { (1, 0) } else { (2, 1) };
        let held = (
            server.loans(vault).unwrap().len(),
            server.assets(vault).unwrap().len(),
        );
        assert_eq!(held, left);
    }
}
