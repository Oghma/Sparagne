import Foundation

/// The columns of a statement no preset and no memory knows, guessed from
/// the names banks give them, in Italian and English. The sample only
/// settles what the names leave open: a column named as a date whose values
/// are not dates is none, and of two as well named the fuller one wins. What
/// it finds prefills the mapping, which the user checks and changes.
nonisolated struct StatementColumnGuess: Equatable, Sendable {
    /// Money out and money in under two headers ("Dare" and "Avere"): the
    /// core reads a single amount column, so nothing is prefilled for it and
    /// the page says why.
    nonisolated struct Split: Equatable, Sendable {
        let moneyOut: String
        let moneyIn: String
    }

    private(set) var date: String?
    private(set) var amount: String?
    private(set) var split: Split?
    private(set) var description: String?

    /// Something to prefill the mapping with.
    var isUseful: Bool { date != nil || amount != nil || description != nil }

    init(headers: [String], sample: [[String]]) {
        let columns = Self.columns(headers: headers, sample: sample)
        date = Self.best(columns.filter(\.holdsDates), Self.dateTerms)

        let amounts = columns.filter { $0.holdsAmounts && !$0.names(anyOf: Self.notAnAmount) }
        let out = amounts.filter { $0.names(anyOf: Self.outTerms) && !$0.names(anyOf: Self.inTerms) }
        let into = amounts.filter { $0.names(anyOf: Self.inTerms) && !$0.names(anyOf: Self.outTerms) }
        let single = amounts.filter { column in
            // A column blank in every row says nothing about the amounts.
            (sample.isEmpty || !column.values.isEmpty)
                && !column.names(anyOf: Self.outTerms) && !column.names(anyOf: Self.inTerms)
        }
        if let found = Self.best(single, Self.amountTerms) {
            amount = found
        } else if let moneyOut = Self.best(out, Self.outTerms), let moneyIn = Self.best(into, Self.inTerms) {
            split = Split(moneyOut: moneyOut, moneyIn: moneyIn)
        }

        let texts = columns.filter { $0.holdsText && !$0.names(anyOf: Self.notADescription) }
        description = Self.best(texts, Self.descriptionTerms)
    }

    // MARK: - Names

    // Best first. A header equal to a term beats one that only holds it
    // among other words.

    private static let dateTerms = [
        "data operazione", "data contabile", "data movimento", "data transazione", "data", "date",
        "transaction date", "booking date", "posting date", "operation date", "data registrazione",
        "completed date", "started date", "datetime", "timestamp", "giorno", "data valuta", "value date",
    ]
    private static let amountTerms = [
        "importo", "amount", "importo eur", "amount eur", "importo euro", "importo netto", "net amount",
        "ammontare", "valore", "value", "totale", "total",
    ]
    private static let outTerms = [
        "uscite", "uscita", "dare", "addebiti", "addebito", "debit", "debits", "paid out", "money out",
        "withdrawal", "withdrawals",
    ]
    private static let inTerms = [
        "entrate", "entrata", "avere", "accrediti", "accredito", "credit", "credits", "paid in", "money in",
        "deposit", "deposits",
    ]
    private static let descriptionTerms = [
        "descrizione operazione", "descrizione", "description", "transaction description", "causale",
        "dettagli", "dettaglio", "details", "memo", "merchant", "esercente", "payee", "beneficiario",
        "controparte", "counterparty", "narrative", "reference", "riferimento", "note", "notes", "operazione",
    ]
    /// Words of a number that is not the row's own amount.
    private static let notAnAmount = [
        "saldo", "balance", "costo", "costi", "commissione", "commissioni", "fee", "fees", "original",
        "originale", "cashback", "cambio", "rate", "valuta", "currency", "divisa", "data", "date", "card",
        "carta", "conto", "account", "iban", "numero", "number",
    ]
    private static let notADescription = [
        "data", "date", "importo", "amount", "tipo", "type", "codice", "code", "abi", "categoria", "category",
        "valuta", "currency",
    ]

    /// The header that names one of `terms` best: the better term, then the
    /// column filled in on more rows, then the first of the file.
    private static func best(_ columns: [Column], _ terms: [String]) -> String? {
        columns.enumerated()
            .compactMap { position, column in
                column.rank(in: terms).map { (header: column.header, key: [$0, -column.values.count, position]) }
            }
            .min { $0.key.lexicographicallyPrecedes($1.key) }?
            .header
    }

    // MARK: - Columns

    private nonisolated struct Column {
        let header: String
        /// The header in lowercase words without accents or symbols, one
        /// space between them and around them: `Importo (€)` is ` importo `.
        let name: String
        /// Its values in the sample, the blank ones left out.
        let values: [String]
        /// The sample has rows and this column says nothing in any.
        let isBlank: Bool

        func names(anyOf terms: [String]) -> Bool {
            terms.contains { name.contains(" \($0) ") }
        }

        /// How well the header names one of `terms`, lower being better;
        /// `nil` when it names none. A header holding several is ranked by
        /// the longest, so "Data valuta addebito" is a value date.
        func rank(in terms: [String]) -> Int? {
            if let exact = terms.firstIndex(where: { name == " \($0) " }) { return exact }
            let held = terms.enumerated().filter { name.contains(" \($0.element) ") }
            return held.max { $0.element.count < $1.element.count }.map { terms.count + $0.offset }
        }

        var holdsDates: Bool { !isBlank && values.allSatisfy(StatementColumnGuess.readsAsDate) }
        /// Blank counts: money in may be missing from every row of a sample.
        var holdsAmounts: Bool { values.allSatisfy(StatementColumnGuess.readsAsAmount) }
        var holdsText: Bool {
            guard !isBlank else { return false }
            return values.isEmpty || !values.allSatisfy {
                StatementColumnGuess.readsAsDate($0) || StatementColumnGuess.readsAsAmount($0)
            }
        }
    }

    /// The file's columns, without the unnamed ones and the repeats of a
    /// name, which a mapping cannot tell apart.
    private static func columns(headers: [String], sample: [[String]]) -> [Column] {
        var seen: Set<String> = []
        return headers.enumerated().compactMap { index, header -> Column? in
            let words = header
                .folding(options: .diacriticInsensitive, locale: nil)
                .lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            guard !words.isEmpty, seen.insert(header.trimmed.lowercased()).inserted else { return nil }
            let values = sample
                .compactMap { row in index < row.count ? row[index].trimmed : nil }
                .filter { !$0.isEmpty }
            return Column(
                header: header,
                name: " " + words.joined(separator: " ") + " ",
                values: values,
                isBlank: !sample.isEmpty && values.isEmpty
            )
        }
    }

    // MARK: - Values

    /// `31/12/2026`, `2026-12-31 10:22`, `20261231`, `31 dic 2026`.
    static func readsAsDate(_ value: String) -> Bool {
        let shapes = [
            #"^\d{1,4}[/.\-]\d{1,2}[/.\-]\d{1,4}(\D|$)"#,
            #"^(19|20)\d{6}$"#,
            #"^\d{1,2}[ ./\-]\p{L}{3,}\.?[ ./\-]+\d{2,4}"#,
        ]
        return shapes.contains { value.range(of: $0, options: .regularExpression) != nil }
    }

    /// A number, whatever its marks, sign or currency: `-3,20`,
    /// `1.850,00 €`, `EUR 12.50`.
    static func readsAsAmount(_ value: String) -> Bool {
        guard !readsAsDate(value) else { return false }
        // Known codes only: any three capitals would take «BAR 12» for money.
        let code = "EUR|USD|GBP|CHF|JPY|CAD|AUD|SEK|NOK|DKK|PLN|CZK|HUF|RON"
        let shape = #"^(\#(code)|[€$£])?\s*[+\-−]?\s*([€$£]\s*)?\d[\d.,'’\s]*[+\-]?\s*(\#(code)|[€$£])?$"#
        return value.range(of: shape, options: .regularExpression) != nil
    }
}
