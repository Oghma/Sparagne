import Foundation
import Testing

@testable import Sparagne

/// The refused-changes list names each command in words, not by its tag.
struct CommandKindNamesTests {
    /// Every tag `Command::kind_name()` returns (`core/src/command.rs`),
    /// copied here so a new command without a name fails this test.
    static let kinds = [
        "create_vault", "rename_vault", "delete_vault",
        "create_wallet", "rename_wallet", "archive_wallet", "restore_wallet",
        "create_flow", "update_flow", "archive_flow", "restore_flow",
        "create_category", "rename_category", "archive_category", "restore_category",
        "add_alias", "remove_alias", "merge_category",
        "income", "expense", "refund",
        "transfer_wallet", "transfer_flow", "update_transaction", "void_transaction",
        "restore_transaction",
        "create_recurring", "update_recurring", "archive_recurring", "restore_recurring",
        "execute_recurring", "skip_recurring",
        "create_allocation_plan", "update_allocation_plan", "execute_allocation",
        "skip_allocation", "reopen_allocation",
        "create_loan", "update_loan", "set_loan_recurring", "archive_loan", "restore_loan",
        "add_loan_event", "remove_loan_event", "delete_loan",
        "set_loan_payers", "set_loan_owners", "clear_loan_owners", "set_loan_asset",
        "create_asset", "update_asset", "archive_asset", "restore_asset", "delete_asset",
        "create_holding", "update_holding", "archive_holding", "restore_holding", "delete_holding",
        "set_holding_price", "remove_holding_price",
        "add_holding_operation", "update_holding_operation", "remove_holding_operation", "restore_holding_operation",
        "set_holding_plan", "skip_holding_installment", "reopen_holding_installment",
    ]

    @Test("Every one of the 68 command kinds has its own name")
    func everyKindIsNamed() {
        #expect(Self.kinds.count == 68)
        let names = Self.kinds.map(CommandKindNames.name(for:))
        for (kind, name) in zip(Self.kinds, names) {
            #expect(name != kind, "\(kind) has no name")
            #expect(!name.isEmpty)
        }
        #expect(Set(names).count == names.count)
    }

    @Test("A kind the table does not know is shown as it is")
    func unknownKindFallsBack() {
        #expect(CommandKindNames.name(for: "split_transaction") == "split_transaction")
    }
}
