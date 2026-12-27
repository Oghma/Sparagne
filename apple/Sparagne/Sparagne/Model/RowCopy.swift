import SparagneCore

/// The command that writes a stored row again, as a new one: a kind change, a copy, a restore.
nonisolated enum RowCopy {
    /// `view` with every field it has now, but for those given: another kind
    /// of entry, another amount, another moment. The date keeps its offset,
    /// the category is the stored name (blank for Uncategorized), and the
    /// person is named unless it is `author`, who the core falls back to.
    ///
    /// `nil` for what no command writes: an opening balance, whose category no
    /// entry may name, or an entry turned into a transfer.
    static func command(
        of view: TransactionView,
        as kind: TransactionKind? = nil,
        amount: Int64? = nil,
        occurredAt: OffsetDateTime? = nil,
        author: String
    ) -> Command? {
        guard !TransactionRow.isOpening(view.category, isSystem: view.categoryIsSystem) else { return nil }
        let amount = amount ?? view.amount
        let occurredAt = occurredAt ?? view.occurredAt
        let note = view.note.flatMap { $0.isEmpty ? nil : $0 }
        let entry = Entry(
            amount: amount,
            walletId: view.walletId,
            flowId: view.flowId,
            category: AppStore.storedCategory(view),
            note: note,
            occurredAt: occurredAt,
            // The author compared as `AppStore.explicitPerson` compares it: the
            // local name and the synced username of one person differ in case.
            person: view.person.lowercased() == author.lowercased() ? nil : view.person
        )
        switch kind ?? view.kind {
        case .expense: return .expense(entry)
        case .income: return .income(entry)
        case .refund: return .refund(entry)
        case .transferWallet:
            guard let from = view.fromId, let to = view.toId else { return nil }
            return .transferWallet(amount: amount, fromWalletId: from, toWalletId: to, note: note, occurredAt: occurredAt)
        case .transferFlow:
            guard let from = view.fromId, let to = view.toId else { return nil }
            return .transferFlow(amount: amount, fromFlowId: from, toFlowId: to, note: note, occurredAt: occurredAt)
        }
    }
}
