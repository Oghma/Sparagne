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

        // Whatever sign money out has, and with zeros in the other column.
        let signed = Self.guess("Date;Debit;Credit", "2026-09-16;-3.20;0.00", "2026-09-17;0.00;1500.00")
        #expect(signed.split == .init(moneyOut: "Debit", moneyIn: "Credit"))
        #expect(signed.amount == nil)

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

    // MARK: - Date formats

    @Test("Each date format is shown as it would write a date of the file, with the file's separator and year")
    func dateExamples() {
        let short = StatementDateExample.among(["", "03.04.26", "31.12.26"])
        #expect(StatementDateChoice.dayMonthYear.label(for: short) == "31.12.26")
        #expect(StatementDateChoice.monthDayYear.label(for: short) == "12.31.26")
        #expect(StatementDateChoice.isoDate.label(for: short) == "2026-12-31")
        #expect(StatementDateChoice.compactDate.label(for: short) == "20261231")

        let american = StatementDateExample.among(["12/31/2026"])
        #expect(StatementDateChoice.monthDayYear.label(for: american) == "12/31/2026")
        #expect(StatementDateChoice.dayMonthYear.label(for: american) == "31/12/2026")

        let timed = StatementDateExample.among(["2026-12-31 10:22:03"])
        #expect(StatementDateChoice.isoDateTime.label(for: timed) == "2026-12-31 10:22:03")
        #expect(StatementDateChoice.dateTimeUtc.label(for: timed) == "2026-12-31 10:22:03 UTC")
        #expect(StatementDateChoice.dayMonthYearTime.label(for: timed) == "31/12/2026 10:22:03")

        // Nothing to read: an example all the same.
        #expect(StatementDateExample.among(["BAR"]) == .standard)
        #expect(StatementDateChoice.dayMonthYear.label == "16/09/2026")
    }

    @Test("A date that reads both ways is shown as the file writes it, saying which number is the day")
    func ambiguousDate() {
        let example = StatementDateExample.among(["03/04/2026"])
        let dayFirst = StatementDateChoice.dayMonthYear.label(for: example)
        let monthFirst = StatementDateChoice.monthDayYear.label(for: example)
        #expect(dayFirst.hasPrefix("03/04/2026"))
        #expect(monthFirst.hasPrefix("03/04/2026"))
        #expect(dayFirst != monthFirst)
    }

    @Test("Every choice gives a format that reads back as itself, and any other pattern is custom")
    func dateChoicesRoundTrip() {
        let example = StatementDateExample.among(["31.12.26 10:22"])
        for choice in StatementDateChoice.allCases where choice != .custom {
            #expect(StatementDateChoice(choice.format(keeping: .isoDate, example: example)) == choice)
        }
        #expect(StatementDateChoice.dayMonthYearTime.format(keeping: .isoDate, example: example)
            == .custom(pattern: "%d.%m.%y %H:%M"))
        #expect(StatementDateChoice(.custom(pattern: "%d %b %Y")) == .custom)
        #expect(StatementDateChoice.custom.format(keeping: .custom(pattern: "%d %b %Y"), example: example)
            == .custom(pattern: "%d %b %Y"))
        #expect(StatementDateChoice.custom.format(keeping: .isoDate, example: example) == .custom(pattern: "%Y-%m-%d"))
    }

    @Test("A day-first date with its time, a pattern the menu offers, is read by the core")
    func dayMonthTimeIsRead() async throws {
        let store = try await StatementFixture.vault()
        let model = StatementImportModel(store: store, mappings: try StatementFixture.mappings())
        await model.load(
            data: Data("Data;Importo;Descrizione\n31.12.26 10:22;-3,20;BAR CENTRALE\n".utf8), fileName: "banca.csv"
        )
        let example = StatementDateExample.among(model.sampleValues(of: model.mapping.dateColumn))
        model.chooseDateFormat(StatementDateChoice.dayMonthYearTime.format(keeping: model.mapping.dateFormat, example: example))
        await model.refreshPreview()
        let row = try StatementFixture.row(model, line: 2)
        #expect(row.status == .new)
        #expect(row.occurredAt?.hasPrefix("2026-12-31T10:22") == true)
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
        #expect(!model.mapping.splitsAmount)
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

    @Test("A bank writing 1.850,00 previews its thousands, the decimal comma guessed against a file that does not suggest it")
    func thousandsApart() async throws {
        let store = try await StatementFixture.vault()
        let model = StatementImportModel(store: store, mappings: try StatementFixture.mappings())
        let file = "Data,Importo,Descrizione\n16/09/2026,\"1.850,00\",STIPENDIO\n17/09/2026,\"-12.345,60\",AUTO\n"
        await model.load(data: Data(file.utf8), fileName: "banca.csv")
        #expect(model.mapping.amountColumn == "Importo")

        await model.refreshPreview()
        #expect(model.mapping.decimalComma)
        #expect(try StatementFixture.row(model, line: 2).amount == 185_000)
        let out = try StatementFixture.row(model, line: 3)
        #expect(out.amount == 1_234_560)
        #expect(out.kind == .expense)
    }

    @Test("A bank with money out and money in apart opens on the two columns, imports them, and remembers them")
    func splitAmountsInTheSheet() async throws {
        let store = try await StatementFixture.vault()
        let mappings = try StatementFixture.mappings()
        let model = StatementImportModel(store: store, mappings: mappings)
        // Money out signed, a decimal point the `;` does not suggest.
        let file = "Data;Dare;Avere;Causale\n16/09/2026;-3.20;;BAR\n17/09/2026;;1500.00;STIPENDIO\n18/09/2026;1.00;2.00;ERRORE\n"
        await model.load(data: Data(file.utf8), fileName: "banca.csv")

        #expect(model.source == .blank)
        #expect(model.mapping.splitsAmount)
        #expect(model.mapping.amountColumn == "")
        #expect(model.mapping.amountColumns == ["Dare", "Avere"])
        #expect(model.mappingIsComplete)
        await model.refreshPreview()
        #expect(model.previewProblem == nil)
        #expect(!model.mapping.decimalComma)
        let out = try StatementFixture.row(model, line: 2)
        #expect(out.status == .new)
        #expect(out.kind == .expense)
        #expect(out.amount == 320)
        let into = try StatementFixture.row(model, line: 3)
        #expect(into.kind == .income)
        #expect(into.amount == 150_000)

        // A row with both says which columns to check, and why.
        let both = try StatementFixture.row(model, line: 4)
        guard case .invalid(let code, let message) = both.status else {
            Issue.record("a row with both amounts should be invalid, got \(both.status)")
            return
        }
        #expect(code == "invalid_amount")
        let why = StatementText.why(both, in: model)
        #expect(why.count == 2)
        #expect(why.last == message)

        // Remembered for the next file with this header, in any case.
        let vaultId = try #require(store.currentVault?.id)
        mappings.remember(model.mapping, vaultId: vaultId, headers: ["Data", "Dare", "Avere", "Causale"])
        let next = StatementImportModel(store: store, mappings: mappings)
        await next.load(data: Data(file.replacing("Dare", with: "DARE").utf8), fileName: "banca.csv")
        #expect(next.source == .remembered)
        #expect(next.mapping.amountColumns == ["DARE", "Avere"])
        #expect(next.mappingIsComplete)
    }

    @Test("The amount moves between one column and two, never naming both, and waits for the columns not guessed")
    func splitAmountsPicked() async throws {
        let store = try await StatementFixture.vault()
        let model = StatementImportModel(store: store, mappings: try StatementFixture.mappings())
        let file = "Data;Dare;Avere;Netto;Causale\n16/09/2026;3,20;;-3,20;BAR\n"
        await model.load(data: Data(file.utf8), fileName: "banca.csv")
        #expect(model.mapping.amountColumns == ["Dare", "Avere"])

        model.setSplitsAmount(false)
        #expect(!model.mapping.splitsAmount)
        #expect(model.mapping.amountColumns.isEmpty)
        #expect(!model.mappingIsComplete)
        model.mapping.amountColumn = "Netto"
        #expect(model.mappingIsComplete)
        await model.refreshPreview()
        let single = try StatementFixture.row(model, line: 2)

        model.setSplitsAmount(true)
        #expect(model.mapping.amountColumn == "")
        #expect(model.mapping.amountColumns == ["Dare", "Avere"])
        // Half of the pair is not enough.
        model.mapping.moneyInColumn = ""
        #expect(!model.mappingIsComplete)
        #expect(model.previewInput == nil)
        model.mapping.moneyInColumn = "Avere"
        await model.refreshPreview()
        // The same movement, read either way.
        #expect(try StatementFixture.row(model, line: 2).commandId == single.commandId)
    }
}
