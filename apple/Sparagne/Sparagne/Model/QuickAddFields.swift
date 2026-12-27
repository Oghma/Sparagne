import Foundation
import SparagneCore

/// One control under the ⌘K line: a field, what the line says for it now, and
/// what can be picked instead.
struct QuickAddField: Identifiable {
    /// One thing to pick: what the menu says, and the word it writes in the
    /// line; `nil` when no word finds it, so it can only be typed.
    struct Choice: Identifiable, Hashable {
        let label: String
        let word: String?

        var id: String { label }
    }

    enum State: Hashable {
        /// The line says it.
        case said
        /// The line does not, and this is what will be written.
        case fallback
        /// The line does not, and has to.
        case missing
    }

    let field: QuickAddLine.Field
    let title: String
    let value: String
    let state: State
    let choices: [Choice]
    /// What the field is and the symbol that types it.
    let help: String

    var id: QuickAddLine.Field { field }
}

/// The names a vault gives the ⌘K panel's controls, and what an entry gets
/// when the line does not say.
struct QuickAddVault {
    /// A flow by the name the core knows, and the one the app shows
    /// (Unallocated has one per language).
    struct Flow: Hashable {
        let name: String
        let label: String
    }

    var categories: [String] = []
    var wallets: [String] = []
    var flows: [Flow] = []
    var people: [String] = []
    /// `nil` when the line has to say it.
    var wallet: String?
    var flow: String?
    var person: String?

    /// The controls of `line`, in the order of its kind's fields.
    func fields(of line: QuickAddLine, today: NaiveDate) -> [QuickAddField] {
        line.kind.fields.map { field in
            let said = line.value(of: field).map { shown($0, for: field, kind: line.kind, today: today) }
            let fallback = fallback(for: field)
            return QuickAddField(
                field: field,
                title: Self.title(of: field),
                value: said ?? fallback ?? String(localized: "to choose"),
                state: said != nil ? .said : fallback != nil ? .fallback : .missing,
                choices: choices(for: field, kind: line.kind, today: today),
                help: Self.help(for: field, kind: line.kind)
            )
        }
    }

    private func fallback(for field: QuickAddLine.Field) -> String? {
        switch field {
        case .category: String(localized: "Uncategorized")
        case .wallet: wallet
        case .flow: flow
        case .person: person
        case .date: String(localized: "today")
        case .from, .to: nil
        }
    }

    /// The name a part of it finds, the day a short form means; what is typed
    /// when it finds nothing, for ↩ to say why.
    private func shown(_ value: String, for field: QuickAddLine.Field, kind: QuickAddLine.Kind, today: NaiveDate) -> String {
        switch field {
        case .category:
            let key = Self.categoryKey(value)
            return categories.first { Self.categoryKey($0) == key } ?? value
        case .date: return Self.day(value, today: today) ?? value
        case .person: return QuickAddLine.match(value, among: people) ?? value
        case .wallet, .flow, .from, .to:
            guard isFlow(field, kind) else { return QuickAddLine.match(value, among: wallets) ?? value }
            let name = QuickAddLine.match(value, among: flows.map(\.name))
            return flows.first { $0.name == name }?.label ?? value
        }
    }

    private func choices(for field: QuickAddLine.Field, kind: QuickAddLine.Kind, today: NaiveDate) -> [QuickAddField.Choice] {
        switch field {
        case .category:
            return categories.map { .init(label: $0, word: QuickAddLine.categoryWord(for: $0)) }
        case .date:
            return Self.recentDays(today).map { day in
                let word = QuickAddLine.dateWord(for: day, today: today)
                // Today and yesterday are words; the others read better with
                // their weekday.
                return .init(label: word.contains("/") ? RecurringDayText.weekday(day) : word, word: word)
            }
        case .person:
            return people.map { .init(label: $0, word: QuickAddLine.word(for: $0, among: people)) }
        case .wallet, .flow, .from, .to:
            guard isFlow(field, kind) else {
                return wallets.map { .init(label: $0, word: QuickAddLine.word(for: $0, among: wallets)) }
            }
            let names = flows.map(\.name)
            return flows.map { .init(label: $0.label, word: QuickAddLine.word(for: $0.name, among: names)) }
        }
    }

    private func isFlow(_ field: QuickAddLine.Field, _ kind: QuickAddLine.Kind) -> Bool {
        field == .flow || kind == .transferFlow
    }

    // MARK: - Words

    private static func title(of field: QuickAddLine.Field) -> String {
        switch field {
        case .category: String(localized: "Category")
        case .wallet: String(localized: "Wallet")
        case .flow: String(localized: "Flow")
        case .person: String(localized: "Person")
        case .date: String(localized: "Day")
        case .from: String(localized: "From")
        case .to: String(localized: "To")
        }
    }

    private static func help(for field: QuickAddLine.Field, kind: QuickAddLine.Kind) -> String {
        switch (field, kind) {
        case (.category, _): String(localized: "What the money was for. Or type # and the category's name")
        case (.wallet, _): String(localized: "Where the money leaves or arrives. Or type @ and the wallet's name")
        case (.flow, _): String(localized: "The part of the budget it counts in. Or type > and the flow's name")
        case (.person, _): String(localized: "Who the entry is for. Or type ! and the person's name")
        case (.date, _): String(localized: "When it happened. Or type the day: yesterday, 5/9 or -3d")
        case (.from, .transferFlow): String(localized: "The flow the money leaves. Or type > and its name")
        case (.to, .transferFlow): String(localized: "The flow the money goes to. Or type a second > and its name")
        case (.from, _): String(localized: "The wallet the money leaves. Or type @ and its name")
        case (.to, _): String(localized: "The wallet the money goes to. Or type a second @ and its name")
        }
    }

    /// Case, accents and signs aside, as the core compares categories.
    private static func categoryKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }

    // MARK: - Days

    /// Today and the six days before it.
    private static func recentDays(_ today: NaiveDate) -> [NaiveDate] {
        (0...6).compactMap { ago in
            ago == 0 ? today : try? resolveDateSpec(spec: .daysAgo(UInt32(ago)), today: today)
        }
    }

    /// The day `word` means, through the core so that it is the one written;
    /// `nil` for one that does not exist.
    static func date(_ word: String, today: NaiveDate) -> NaiveDate? {
        guard case .entry(_, _, _, _, _, _, let spec?, _)? = try? parseQuickAdd(input: "1 \(word)", currency: .eur) else {
            return nil
        }
        return try? resolveDateSpec(spec: spec, today: today)
    }

    private static func day(_ word: String, today: NaiveDate) -> String? {
        guard let day = date(word, today: today) else { return nil }
        let short = QuickAddLine.dateWord(for: day, today: today)
        return short.contains("/") ? RecurringDayText.short(day, today: today) : short
    }
}

extension QuickAddVault {
    /// The vault on screen. An entry with no wallet goes to the last one
    /// written to, or to the only one there is (`AppStore.submit`).
    init(_ store: AppStore) {
        categories = store.categories.filter { !$0.isSystem && !$0.archived }.map(\.name)
        wallets = store.wallets.map(\.name)
        flows = store.flows.map { Flow(name: $0.name, label: store.flowName($0)) }
        people = AppStore.folded(store.assignablePeople)
        wallet = store.wallets.first { $0.id == store.lastWalletId }?.name ?? (wallets.count == 1 ? wallets.first : nil)
        let sticky = store.flows.first { $0.id == store.lastFlowId } ?? store.flows.first(where: \.isUnallocated)
        flow = sticky.map(store.flowName)
        person = store.currentAuthor
    }
}

// MARK: - What the line reads as

extension QuickAddLine.Kind {
    var title: String {
        switch self {
        case .expense: TransactionKind.expense.title
        case .income: TransactionKind.income.title
        case .refund: TransactionKind.refund.title
        case .transferWallet: String(localized: "Transfer between wallets")
        case .transferFlow: String(localized: "Transfer between flows")
        }
    }

    /// What it is, and how it is typed.
    var help: String {
        switch self {
        case .expense: String(localized: "Money spent. Or type the amount alone, or with - before it")
        case .income: String(localized: "Money received. Or type + before the amount")
        case .refund: String(localized: "Money back from an expense. Or type r before the amount")
        case .transferWallet: String(localized: "Money moved from one of your wallets to another. Or type tw> before the amount")
        case .transferFlow: String(localized: "Money moved from one flow to another. Or type tf> before the amount")
        }
    }
}

/// The two parts of the line no control shows: the amount as it was read, so
/// that `1.400` is seen to be a thousand and more, and the description, which
/// is whatever is left.
struct QuickAddReading: Equatable {
    let amount: String
    let description: String?

    init(_ parsed: QuickAdd, currency: Currency) {
        let read: (amount: Int64, note: String?) = switch parsed {
        case .entry(_, let amount, let note, _, _, _, _, _): (amount, note)
        case .transferWallet(let amount, _, _, let note, _): (amount, note)
        case .transferFlow(let amount, _, _, let note, _): (amount, note)
        }
        let symbol = switch currency {
        case .eur: "\u{20AC}"
        }
        amount = "\(LedgerMoney.bare(read.amount)) \(symbol)"
        description = read.note.flatMap { $0.isBlank ? nil : $0 }
    }
}
