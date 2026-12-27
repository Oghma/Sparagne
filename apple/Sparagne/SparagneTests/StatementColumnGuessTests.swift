import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The columns guessed from a statement's header and sample, and the date
/// formats shown as the file writes them. Synthetic headers and rows.
struct StatementColumnGuessTests {
    private static func guess(_ header: String, _ rows: String...) -> StatementColumnGuess {
        StatementColumnGuess(
            headers: header.components(separatedBy: ";"),
            sample: rows.map { $0.components(separatedBy: ";") }
        )
    }

    // MARK: - Columns

    @Test("A plain Italian or English header gives its date, amount and description away, whatever its case and symbols")
    func plainHeaders() {
        let italian = Self.guess("DATA;IMPORTO (€);Descrizione", "16/09/2026;-3,20;BAR CENTRALE")
        #expect(italian.date == "DATA")
        #expect(italian.amount == "IMPORTO (€)")
        #expect(italian.description == "Descrizione")
        #expect(italian.split == nil)
        #expect(italian.isUseful)

        let english = Self.guess("Date;Amount;Currency;Memo", "2026-09-16;-3.20;EUR;BAR CENTRALE")
        #expect(english.date == "Date")
        #expect(english.amount == "Amount")
        #expect(english.description == "Memo")
    }

    @Test("The booking date beats the value date, and a cost or a balance is not the amount")
    func amongLookalikes() {
        let guess = Self.guess(
            "Data valuta;Data contabile;Costo;Importo;Saldo;Tipo operazione;Causale",
            "17/09/2026;16/09/2026;0,00;-3,20;507,26;POS;BAR CENTRALE"
        )
        #expect(guess.date == "Data contabile")
        #expect(guess.amount == "Importo")
        #expect(guess.description == "Causale")
    }

    @Test("The sample settles what the names leave open: values that are no date or no amount rule a column out, and the fuller of two wins")
    func sampleDecides() {
        let guess = Self.guess(
            "Data;Data di inizio;Data di fine;Valore;Importo EUR",
            "sì;16/09/2026;;alto;-3,20",
            "no;17/09/2026;17/09/2026;basso;1.500,00"
        )
        #expect(guess.date == "Data di inizio")
        #expect(guess.amount == "Importo EUR")

        // The names alone, for a file with no rows.
        let empty = Self.guess("Data;Importo;Descrizione")
        #expect(empty.date == "Data")
        #expect(empty.amount == "Importo")
        #expect(empty.description == "Descrizione")
    }

    @Test("Money out and money in under two headers are reported as such, never one of them as the amount")
    func splitAmounts() {
        let bank = Self.guess(
            "Data contabile;Uscite;Entrate;Descrizione operazione",
            "16/09/2026;3,20;;BAR CENTRALE",
            "17/09/2026;12,00;;EDICOLA"
        )
        #expect(bank.amount == nil)
        #expect(bank.split == .init(moneyOut: "Uscite", moneyIn: "Entrate"))
        #expect(bank.description == "Descrizione operazione")

        let ledger = Self.guess("Data;Dare;Avere;Causale", "16/09/2026;3,20;;BAR", "17/09/2026;;1.500,00;STIPENDIO")
        #expect(ledger.split == .init(moneyOut: "Dare", moneyIn: "Avere"))

        // A single amount beside them is what the import reads.
        #expect(Self.guess("Date;Debit;Credit;Amount", "2026-09-16;3.20;;-3.20").split == nil)
        // One column saying which way the money went is no amount.
        #expect(Self.guess("Data;Importo;Dare/Avere", "16/09/2026;3,20;D").amount == "Importo")
    }

    @Test("A header that names nothing known guesses nothing")
    func unknownHeader() {
        let guess = Self.guess("a;b;;b", "1;2;3;4")
        #expect(!guess.isUseful)
        #expect(guess.split == nil)
    }

    @Test("Dates and amounts are told apart by how they are written")
    func valueShapes() {
        for date in ["31/12/2026", "2026-12-31", "2026-12-31 10:22:03", "31.12.26", "20261231", "31 dic 2026"] {
            #expect(StatementColumnGuess.readsAsDate(date), "\(date)")
            #expect(!StatementColumnGuess.readsAsAmount(date), "\(date)")
        }
        for amount in ["-3,20", "1.850,00", "1.850,00 €", "EUR 12.50", "12", "+0.5"] {
            #expect(StatementColumnGuess.readsAsAmount(amount), "\(amount)")
            #expect(!StatementColumnGuess.readsAsDate(amount), "\(amount)")
        }
        #expect(!StatementColumnGuess.readsAsAmount("BAR 12"))
        #expect(!StatementColumnGuess.readsAsDate("BAR 12"))
    }

    // MARK: - In the sheet

    @Test("An unknown bank opens on the columns guessed, formats included, and previews once the wallet is chosen")
    func unknownBankOpensPrefilled() async throws {
        let store = try await StatementFixture.vault()
        let model = StatementImportModel(store: store, mappings: try StatementFixture.mappings())
        let file = "Data;Importo;Descrizione\n2026-09-16;-3.20;BAR CENTRALE\n"
        await model.load(data: Data(file.utf8), fileName: "banca.csv")

        #expect(model.source == .blank)
        #expect(model.mapping.dateColumn == "Data")
        #expect(model.mapping.amountColumn == "Importo")
        #expect(model.mapping.descriptionColumns == ["Descrizione"])
        #expect(model.splitAmounts == nil)
        #expect(model.optionalColumnsUsed == 0)

        // The vault's one wallet is chosen already.
        await model.refreshPreview()
        #expect(model.mapping.dateFormat == .isoDate)
        #expect(!model.mapping.decimalComma)
        let row = try StatementFixture.row(model, line: 2)
        #expect(row.status == .new)
        #expect(row.amount == 320)
        #expect(row.payee == "BAR CENTRALE")

        // A preset says its columns itself.
        await model.load(data: Data(StatementFixture.card.utf8), fileName: "card.csv")
        #expect(model.columnGuess == nil)
        #expect(model.optionalColumnsUsed > 0)
    }

    @Test("Two amount columns leave the amount to the user, and the page says so until another column is picked")
    func splitAmountsInTheSheet() async throws {
        let store = try await StatementFixture.vault()
        let model = StatementImportModel(store: store, mappings: try StatementFixture.mappings())
        let file = "Data;Dare;Avere;Netto;Causale\n16/09/2026;3,20;;-3,20;BAR\n"
        await model.load(data: Data(file.utf8), fileName: "banca.csv")

        #expect(model.mapping.amountColumn == "")
        #expect(!model.mappingIsComplete)
        #expect(model.splitAmounts == .init(moneyOut: "Dare", moneyIn: "Avere"))
        model.mapping.amountColumn = "Dare"
        #expect(model.splitAmounts != nil)
        model.mapping.amountColumn = "Netto"
        #expect(model.splitAmounts == nil)
    }
}
