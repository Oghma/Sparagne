import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The ⌘K line edited by the panel's controls (`QuickAddLine`), held to what
/// the core reads in the text it writes.
struct QuickAddLineTests {
    /// The guide's lines and a few more, with every way to write the head.
    private static var examples: [String] {
        QuickAddGuide.rules.map(\.example) + [
            "12", "12 pizza", "r12 scarpe", "R 12", "+ 1.800,50 stipendio", "- 3 caffè",
            "-12,50 pizza e birra #cibo @contanti >spesa !elisa ieri", "tw>100 @a @b", "TF> 50 >a >b nota 5/9",
            "-30 pizza! #1 @x !!! -3d", "5 # @ > !",
            "rimborso 20 scarpe #abiti", "Refund 1.400 @bank ieri", "entrata 1200 stipendio", "INCOME + 5 gift",
            "spesa 12,50 pizza !elisa", "uscita -12 rimborso", "expense 3",
        ]
    }

    private static func parse(_ line: String) throws -> QuickAdd {
        try parseQuickAdd(input: line, currency: .eur)
    }

    private static func kind(_ parsed: QuickAdd) -> QuickAddLine.Kind {
        switch parsed {
        case .entry(.income, _, _, _, _, _, _, _): .income
        case .entry(.refund, _, _, _, _, _, _, _): .refund
        case .entry: .expense
        case .transferWallet: .transferWallet
        case .transferFlow: .transferFlow
        }
    }

    /// What the core found for each field, the day as today would have it.
    private static func values(_ parsed: QuickAdd) -> [QuickAddLine.Field: String] {
        switch parsed {
        case .entry(_, _, _, let category, let wallet, let flow, _, let person):
            [.category: category, .wallet: wallet, .flow: flow, .person: person].compactMapValues(\.self)
        case .transferWallet(_, let from, let to, _, _), .transferFlow(_, let from, let to, _, _):
            [.from: from, .to: to]
        }
    }

    private static func date(_ parsed: QuickAdd) -> DateSpec? {
        switch parsed {
        case .entry(_, _, _, _, _, _, let date, _): date
        case .transferWallet(_, _, _, _, let date), .transferFlow(_, _, _, _, let date): date
        }
    }

    // MARK: - Reading

    @Test("The kind and the fields read out of a line are the core's, for every example of the guide")
    func readsAsTheCore() throws {
        for example in Self.examples {
            let parsed = try Self.parse(example)
            let line = QuickAddLine(example)
            #expect(line.kind == Self.kind(parsed), "\(example)")
            #expect(line.hasAmount, "\(example)")
            let expected = Self.values(parsed)
            for field in line.kind.fields where field != .date {
                #expect(line.value(of: field) == expected[field], "\(example): \(field)")
            }
            #expect((line.value(of: .date) == nil) == (Self.date(parsed) == nil), "\(example)")
        }
    }

    @Test("Typing r before the amount is a refund at once, with or without a space, and a word is not one")
    func kindWhileTyping() {
        #expect(QuickAddLine("").kind == .expense)
        #expect(QuickAddLine("r").kind == .refund)
        #expect(QuickAddLine("r12").kind == .refund)
        #expect(QuickAddLine("r 12").kind == .refund)
        #expect(QuickAddLine("rent").kind == .expense)
        #expect(QuickAddLine("+").kind == .income)
        #expect(QuickAddLine("tw>").kind == .transferWallet)
        #expect(QuickAddLine("  Tf> 3").kind == .transferFlow)
    }

    @Test("Every word selects the kind the core reads, in both languages and any case, as soon as it is written")
    func kindWords() throws {
        for language in QuickAddLine.WordLanguage.allCases {
            for kind in QuickAddLine.Kind.allCases {
                for word in kind.words(in: language).flatMap({ [$0, $0.uppercased(), $0.capitalized] }) {
                    for text in [word, "\(word) ", "\(word) 1", "\(word) 12 pizza"] {
                        #expect(QuickAddLine(text).kind == kind, "\(text)")
                        #expect(QuickAddLine(text).wordLanguage == language, "\(text)")
                    }
                    #expect(!QuickAddLine("\(word) ").hasAmount)
                    #expect(QuickAddLine("\(word) 12 pizza").amount == "12")
                    #expect(try Self.kind(Self.parse("\(word) 12 pizza")) == kind)
                }
            }
        }
        // No kind without an amount after it, nor after the amount.
        for text in ["entrata pizza", "rimborso #cibo 12", "refund - pizza", "rimborsi 12", "12 entrata", "12 rimborso 5"] {
            #expect(QuickAddLine(text).kind == .expense, "\(text)")
            #expect(QuickAddLine(text).wordLanguage == nil, "\(text)")
        }
    }

    @Test("A field waits for the amount, which the line wants first")
    func amountFirst() {
        for text in ["", "-", "r ", "tw> ", "pizza", "#food"] { #expect(!QuickAddLine(text).hasAmount, "\(text)") }
        for text in ["1", "-1", "r1", "tw>1", ",5"] { #expect(QuickAddLine(text).hasAmount, "\(text)") }
    }

    // MARK: - Picking a kind

    @Test("Picking a kind makes the line one, and picking the first again brings the same row back")
    func everyKind() throws {
        for example in Self.examples {
            let line = QuickAddLine(example)
            let isEntry = line.kind.fields.contains(.category)
            for kind in QuickAddLine.Kind.allCases {
                let text = line.setting(kind)
                #expect(QuickAddLine(text).kind == kind, "\(example) as \(kind): \(text)")
                guard isEntry, kind.fields.contains(.category) else { continue }
                #expect(try Self.kind(Self.parse(text)) == kind)
                let back = QuickAddLine(text).setting(line.kind)
                #expect(try Self.parse(back) == Self.parse(example), "\(example) → \(text) → \(back)")
            }
        }
    }

    @Test("The prefix is written before the amount, before anything is typed too")
    func prefixes() {
        #expect(QuickAddLine("12 pizza").setting(.refund) == "r 12 pizza")
        #expect(QuickAddLine("r12 pizza").setting(.expense) == "-12 pizza")
        #expect(QuickAddLine("-12 pizza ").setting(.income) == "+12 pizza ")
        #expect(QuickAddLine("").setting(.refund) == "r ")
        #expect(QuickAddLine("r ").setting(.transferWallet) == "tw> ")
        #expect(QuickAddLine("tw> ").setting(.income) == "+")
        // Already one: not a character moves.
        #expect(QuickAddLine("12  pizza").setting(.expense) == "12  pizza")
    }

    @Test("A kind written as a word is replaced by the word of the one picked, in the same language")
    func wordForWord() throws {
        #expect(QuickAddLine("rimborso 12 pizza ").setting(.income) == "entrata 12 pizza ")
        #expect(QuickAddLine("Entrata 12 pizza").setting(.expense) == "uscita 12 pizza")
        #expect(QuickAddLine("spesa 12 pizza").setting(.refund) == "rimborso 12 pizza")
        #expect(QuickAddLine("income 12").setting(.refund) == "refund 12")
        #expect(QuickAddLine("rimborso").setting(.income) == "entrata ")
        // Already one: not a character moves.
        #expect(QuickAddLine("spesa  12").setting(.expense) == "spesa  12")
        // No word for a transfer, and none to go back to.
        #expect(QuickAddLine("rimborso 12 @bank").setting(.transferWallet) == "tw> 12 @bank")
        #expect(QuickAddLine("tw> 12 @bank").setting(.refund) == "r 12 @bank")
        // A sign that the new word would contradict goes with the old one.
        for text in ["entrata +12", "entrata + 12", "entrata -12"] {
            #expect(QuickAddLine(text).setting(.refund) == "rimborso 12", "\(text)")
        }
        #expect(QuickAddLine("rimborso 12 pizza").setting(.category, to: "cibo") == "rimborso 12 pizza #cibo ")
    }

    @Test("A sign against the word is refused, and says which of the two to change")
    func signAgainstWord() throws {
        for text in ["entrata -12", "rimborso +12", "refund - 12 pizza", "spesa +12"] {
            let error = try #require(throws: QuickAddError.self) { try Self.parse(text) }
            #expect(error.code == "marker_not_allowed", "\(text)")
            #expect(ErrorMessages.recovery(for: error) != ErrorMessages.recovery(for: QuickAddError.MarkerNotAllowed(message: "")))
            #expect(QuickAddExpectation.next(in: QuickAddLine(text), reading: .failure(error)) == nil)
        }
    }

    @Test("A transfer keeps what it can take and drops what the core would refuse in it")
    func toATransfer() throws {
        let line = QuickAddLine("-12 pizza #food @cash >groceries !elisa 5/9")
        #expect(line.setting(.transferWallet) == "tw> 12 pizza @cash 5/9")
        #expect(line.setting(.transferFlow) == "tf> 12 pizza >groceries 5/9")

        let transfer = QuickAddLine("tw> 100 @bank @cash prelievo")
        #expect(transfer.setting(.expense) == "-100 @bank prelievo")
        #expect(transfer.setting(.transferFlow) == "tf> 100 prelievo")
        #expect(try Self.kind(Self.parse(transfer.setting(.refund))) == .refund)
    }

    @Test("The arrows go through the five kinds and around")
    func cycling() {
        #expect(QuickAddLine.Kind.expense.moved(by: 1) == .income)
        #expect(QuickAddLine.Kind.expense.moved(by: -1) == .transferFlow)
        #expect(QuickAddLine.Kind.transferFlow.moved(by: 1) == .expense)
    }

    // MARK: - Picking a field

    @Test("Every example of the guide can be built from its amount by picking, and reads the same")
    func builtByPicking() throws {
        for example in Self.examples {
            let source = QuickAddLine(example)
            var text = QuickAddLine(try #require(source.amount)).setting(source.kind)
            for field in source.kind.fields {
                if let value = source.value(of: field) { text = QuickAddLine(text).setting(field, to: value) }
            }
            let built = try Self.parse(text)
            let parsed = try Self.parse(example)
            #expect(Self.kind(built) == Self.kind(parsed))
            #expect(Self.values(built) == Self.values(parsed), "\(example): \(text)")
            #expect(Self.date(built) == Self.date(parsed), "\(example): \(text)")
        }
    }

    @Test("A pick takes the place of the field's word and leaves the rest as typed; nil takes the word off")
    func replacing() throws {
        for example in Self.examples {
            let line = QuickAddLine(example)
            for field in line.kind.fields where line.value(of: field) != nil {
                let new = field == .date ? "1/2" : "nuovo"
                let text = line.setting(field, to: new)
                #expect(QuickAddLine(text).value(of: field) == new, "\(example): \(text)")
                for other in line.kind.fields where other != field {
                    #expect(QuickAddLine(text).value(of: other) == line.value(of: other), "\(example): \(text)")
                }
                if field != .from {
                    #expect(QuickAddLine(line.setting(field, to: nil)).value(of: field) == nil, "\(example)")
                }
            }
        }
        #expect(QuickAddLine("-12 #food pizza").setting(.category, to: "bar") == "-12 #bar pizza")
        #expect(QuickAddLine("-12 #food pizza").setting(.category, to: nil) == "-12 pizza")
        #expect(QuickAddLine("-12 pizza #food").setting(.category, to: nil) == "-12 pizza")
        #expect(QuickAddLine("-12 pizza ieri").setting(.date, to: "5/9") == "-12 pizza 5/9 ")
        // A day that does not exist is replaced, not joined by another.
        #expect(QuickAddLine("-12 31/02 pizza").setting(.date, to: "5/9") == "-12 5/9 pizza")
    }

    @Test("A pick ends with a space, so what is typed next is a word of its own")
    func spaceAfter() throws {
        let picked = QuickAddLine("12").setting(.category, to: "food")
        #expect(picked == "12 #food ")
        guard case .entry(_, _, let note, let category, _, _, _, _) = try Self.parse(picked + "pizza") else {
            Issue.record("no entry")
            return
        }
        #expect(note == "pizza" && category == "food")
    }

    @Test("A symbol just typed is completed rather than followed by another")
    func completing() {
        #expect(QuickAddLine("12 pizza #").setting(.category, to: "food") == "12 pizza #food ")
        #expect(QuickAddLine("12 pizza @ ").setting(.wallet, to: "cash") == "12 pizza @cash ")
        #expect(QuickAddLine("tw> 100 @bank @").setting(.to, to: "cash") == "tw> 100 @bank @cash ")
        #expect(QuickAddLine("12 pizza #").setting(.wallet, to: "cash") == "12 pizza # @cash ")
    }

    @Test("The second end of a transfer waits for the first, and a field another kind has is not written")
    func outOfPlace() {
        #expect(QuickAddLine("tw> 100").setting(.to, to: "cash") == "tw> 100")
        #expect(QuickAddLine("tw> 100").setting(.from, to: "bank") == "tw> 100 @bank ")
        #expect(QuickAddLine("tw> 100").setting(.category, to: "food") == "tw> 100")
        #expect(QuickAddLine("12").setting(.from, to: "bank") == "12")
    }

    // MARK: - Names and days as words

    @Test("A name with spaces is written with a word only it has, or whole with dashes")
    func names() {
        let names = ["Conto Rossi", "Conto Verdi", "Contanti", "Carta", "Carta Oro"]
        #expect(QuickAddLine.word(for: "Conto Rossi", among: names) == "Rossi")
        #expect(QuickAddLine.word(for: "Contanti", among: names) == "Contanti")
        // Exact wins over the longer name that starts the same.
        #expect(QuickAddLine.word(for: "Carta", among: names) == "Carta")
        #expect(QuickAddLine.word(for: "Carta Oro", among: names) == "Oro")
        let accounts = ["Conto corrente", "Conto corrente 2", "Conto-corrente"]
        #expect(QuickAddLine.word(for: "Conto corrente", among: Array(accounts.prefix(2))) == "Conto-corrente")
        #expect(QuickAddLine.word(for: "Conto corrente 2", among: accounts) == "2")
        // Beside a name with the very dashes, underscores.
        #expect(QuickAddLine.word(for: "Conto corrente", among: accounts) == "Conto_corrente")
        for among in [names, accounts] {
            for name in among {
                #expect(matchName(text: QuickAddLine.word(for: name, among: among), names: among) == name)
                #expect(matchName(text: QuickAddLine.wholeWord(for: name, among: among), names: among) == name)
            }
        }
    }

    @Test("A day is written so that the core reads the same one")
    func days() throws {
        let today = "2026-10-07"
        #expect(QuickAddLine.dateWord(for: today, today: today) == String(localized: "today"))
        #expect(QuickAddLine.dateWord(for: "2026-10-06", today: today) == String(localized: "yesterday"))
        #expect(QuickAddLine.dateWord(for: "2026-09-05", today: today) == "5/9")
        #expect(QuickAddLine.dateWord(for: "2025-09-05", today: today) == "5/9/2025")
        #expect(QuickAddLine.dateWord(for: "2027-03-01", today: today) == "1/3/2027")
        for day in [today, "2026-10-06", "2026-09-05", "2025-09-05", "2027-03-01", "2026-10-30", "2024-02-29"] {
            #expect(readDay(text: QuickAddLine.dateWord(for: day, today: today), month: nil, today: today) == day)
        }
    }

    // MARK: - What the line still wants

    @Test("An unfinished line says what comes next, a finished or a wrong one nothing")
    func expectations() {
        func next(_ text: String, needsWallet: Bool = false) -> QuickAddExpectation? {
            let reading: Result<QuickAdd, QuickAddError>
            do {
                reading = .success(try Self.parse(text))
            } catch let error as QuickAddError {
                reading = .failure(error)
            } catch {
                Issue.record("\(error)")
                return nil
            }
            return QuickAddExpectation.next(in: QuickAddLine(text), reading: reading, needsWallet: needsWallet)
        }
        for text in ["", "-", "+", "r", "tw>", "tf> ", "rimborso", "Entrata ", "spesa"] { #expect(next(text) == .amount, "\(text)") }
        #expect(next("12 pizza #") == .field(.category, .expense))
        #expect(next("r 12 @") == .field(.wallet, .refund))
        #expect(next("12 >") == .field(.flow, .expense))
        #expect(next("12 !") == .field(.person, .expense))
        #expect(next("tw> 100") == .field(.from, .transferWallet))
        #expect(next("tw>100 @bank") == .field(.to, .transferWallet))
        #expect(next("tf> 100 >a >") == .field(.to, .transferFlow))
        #expect(next("12 #food pizza #") == nil)
        #expect(next("12 pizza") == nil)
        #expect(next("pizza") == nil)
        #expect(next("rimborso pizza") == nil)
        #expect(next("rimborso 12 #") == .field(.category, .refund))
        #expect(next("12 #a #b") == nil)
        #expect(next("12 pizza", needsWallet: true) == .field(.wallet, .expense))
        #expect(next("12 pizza @cash", needsWallet: true) == nil)
        #expect(next("tw> 100 @bank @cash", needsWallet: true) == nil)
    }

    @Test("The amount and the description read as they will be written")
    func reading() throws {
        let entry = QuickAddReading(try Self.parse("1.400 pizza #food e birra"), currency: .eur)
        #expect(entry.amount == "1.400,00 €")
        #expect(entry.description == "pizza e birra")
        #expect(QuickAddReading(try Self.parse("tw> 50 @a @b"), currency: .eur).description == nil)
    }
}

/// The controls under the line (`QuickAddVault`), over a vault.
struct QuickAddVaultTests {
    private static let vault = QuickAddVault(
        categories: ["Ristoranti", "Spesa casa"],
        wallets: ["Conto comune", "Contanti"],
        flows: [.init(name: "unallocated", label: "Non allocato"), .init(name: "Vacanze", label: "Vacanze")],
        people: ["matteo", "elisa"],
        wallet: "Contanti",
        flow: "Non allocato",
        person: "matteo"
    )

    private static func field(_ field: QuickAddLine.Field, of text: String, in vault: QuickAddVault = vault) throws -> QuickAddField {
        try #require(vault.fields(of: QuickAddLine(text), today: "2026-10-07").first { $0.field == field })
    }

    @Test("With nothing said, each control shows what will be written")
    func fallbacks() throws {
        let fields = Self.vault.fields(of: QuickAddLine("12"), today: "2026-10-07")
        #expect(fields.map(\.field) == [.category, .wallet, .flow, .person, .date])
        #expect(fields.map(\.value) == [
            String(localized: "Uncategorized"), "Contanti", "Non allocato", "matteo", String(localized: "today"),
        ])
        #expect(fields.allSatisfy { $0.state == .fallback })
    }

    @Test("What the line says shows by its full name")
    func said() throws {
        let text = "12 #spesa-casa @comune >un !eli 5/9"
        #expect(try Self.field(.category, of: text).value == "Spesa casa")
        #expect(try Self.field(.wallet, of: text).value == "Conto comune")
        #expect(try Self.field(.flow, of: text).value == "Non allocato")
        #expect(try Self.field(.person, of: text).value == "elisa")
        #expect(try Self.field(.date, of: text).value == RecurringDayText.short("2026-09-05", today: "2026-10-07"))
        #expect(try Self.field(.date, of: text).state == .said)
        // A name nothing matches stays as typed.
        #expect(try Self.field(.wallet, of: "12 @boh").value == "boh")
        #expect(try Self.field(.to, of: "tf> 12 >vac >una").value == "Non allocato")
    }

    @Test("A wallet nobody can guess, and the ends of a transfer, are to choose")
    func missing() throws {
        var vault = Self.vault
        vault.wallet = nil
        #expect(try Self.field(.wallet, of: "12", in: vault).state == .missing)
        #expect(try Self.field(.from, of: "tw> 12").state == .missing)
        #expect(try Self.field(.from, of: "tw> 12").choices.map(\.label) == ["Conto comune", "Contanti"])
        #expect(try Self.field(.from, of: "tf> 12").choices.map(\.label) == ["Non allocato", "Vacanze"])
    }

    @Test("Every choice written in the line shows as itself")
    func choices() throws {
        for field in QuickAddLine.Kind.expense.fields {
            for choice in try Self.field(field, of: "12").choices {
                let text = QuickAddLine("12 pizza").setting(field, to: choice.word)
                let shown = try Self.field(field, of: text)
                #expect(shown.state == .said)
                if field != .date { #expect(shown.value == choice.label) }
            }
        }
        #expect(try Self.field(.date, of: "12").choices.count == 7)
    }

    @Test("A wallet, a flow or a person whose every word another has too can be picked")
    func sharedWords() throws {
        let vault = QuickAddVault(
            wallets: ["Conto corrente", "Conto corrente 2"],
            flows: [.init(name: "Spese casa", label: "Spese casa"), .init(name: "Spese casa mare", label: "Spese casa mare")],
            people: ["Anna Maria", "Anna Maria Rossi"]
        )
        for field in [QuickAddLine.Field.wallet, .flow, .person] {
            let choices = try Self.field(field, of: "12", in: vault).choices
            #expect(choices.count == 2)
            for choice in choices {
                let text = QuickAddLine("12 pizza").setting(field, to: choice.word)
                #expect(try Self.field(field, of: text, in: vault).value == choice.label)
            }
        }
    }

    @Test("A row built by picking lands on the wallet, the category, the flow and the person picked")
    func picked() async throws {
        let store = try await TestStore.make(wallet: "Conto comune")
        await store.createWallet(name: "Contanti", openingBalance: 0)
        await store.addRow(
            day: Date(), flowId: nil, category: "Spesa casa", note: "coop", amount: 100, walletId: store.wallets.first?.id
        )
        #expect(store.presentedError == nil)

        // The last wallet written to stands in for one not said.
        let vault = QuickAddVault(store)
        let line = QuickAddLine("r 12 pizza")
        #expect(vault.fields(of: line, today: TestDay.today).first { $0.field == .wallet }?.state == .fallback)

        var text = line.text
        for (field, label) in [(QuickAddLine.Field.category, "Spesa casa"), (.wallet, "Contanti")] {
            let control = try #require(vault.fields(of: QuickAddLine(text), today: TestDay.today).first { $0.field == field })
            let word = try #require(control.choices.first { $0.label == label }?.word)
            text = QuickAddLine(text).setting(field, to: word)
        }
        await store.submit(quickAdd: text)
        #expect(store.presentedError == nil)
        let row = try #require(store.rows.first { $0.absoluteAmount == 1_200 })
        #expect(row.category == "Spesa casa")
        #expect(row.kind == .refund)
        #expect(row.walletId == store.wallets.first { $0.name == "Contanti" }?.id)
    }
}
