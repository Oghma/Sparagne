import Foundation
import SparagneCore

/// The ⌘K line as the panel's controls edit it: the kind and the fields read
/// out of the text, and the text with one of them picked instead of typed.
///
/// The text stays the one thing that is submitted, so a pick is seen as the
/// symbols it stands for. What a word of the line is, the core says
/// (`part`); only the head, the sign and the amount, is found here, because a
/// line being written has one long before the core accepts it.
///
/// A kind typed as a word (`rimborso 12`) stays a word when another is
/// picked, in its own language: whoever writes words may not know the
/// symbols, and `r 12` would give them one to look up. A transfer has no
/// word, so it takes its symbol, and so does what is picked after it.
struct QuickAddLine {
    /// The five kinds, in the order of the panel's control.
    enum Kind: CaseIterable, Hashable, Sendable {
        case expense, income, refund, transferWallet, transferFlow

        /// What is typed for it before the amount. An expense may go without.
        var prefix: String {
            switch self {
            case .expense: "-"
            case .income: "+"
            case .refund: "r "
            case .transferWallet: "tw> "
            case .transferFlow: "tf> "
            }
        }

        /// The words the core takes for it in the sign's place, the one a
        /// pick writes first; none for a transfer.
        func words(in language: WordLanguage) -> [String] {
            switch (self, language) {
            case (.expense, .english): ["expense"]
            case (.expense, .italian): ["uscita", "spesa"]
            case (.income, .english): ["income"]
            case (.income, .italian): ["entrata"]
            case (.refund, .english): ["refund"]
            case (.refund, .italian): ["rimborso"]
            case (.transferWallet, _), (.transferFlow, _): []
            }
        }

        /// What a line of this kind can say besides the amount and the
        /// description.
        var fields: [Field] {
            switch self {
            case .expense, .income, .refund: [.category, .wallet, .flow, .person, .date]
            case .transferWallet, .transferFlow: [.from, .to, .date]
            }
        }

        /// The kind `step` places further in the control, around its ends.
        func moved(by step: Int) -> Kind {
            let all = Self.allCases
            let index = (all.firstIndex(of: self) ?? 0) + step
            return all[((index % all.count) + all.count) % all.count]
        }
    }

    /// The languages a kind's word is taken in, whatever the app's.
    enum WordLanguage: CaseIterable, Sendable { case english, italian }

    enum Field: Hashable, Sendable {
        case category, wallet, flow, person, date
        /// The two ends of a transfer.
        case from, to
    }

    /// What the core takes a word after the amount for, on its own.
    private enum Part { case category, wallet, flow, person, date, note }

    private struct Word {
        let range: Range<String.Index>
        let field: Field?
    }

    let text: String
    let kind: Kind
    /// The language of the word the kind is written with; `nil` when it is a
    /// symbol, or nothing.
    let wordLanguage: WordLanguage?
    /// The first word after the kind's prefix or word, without a sign, where
    /// the amount goes.
    let amount: String?
    /// The words after the amount.
    private let words: [Word]

    init(_ text: String) {
        self.text = text
        var all = Self.wordRanges(in: text[...])
        guard let first = all.first else {
            (kind, wordLanguage, amount, words) = (.expense, nil, nil, [])
            return
        }
        let head = text[first]
        let word = Self.kindWord(at: all, in: text)
        wordLanguage = word?.language
        // The amount's word, when it touches the prefix (`-12`, `r12`).
        var glued: Substring?
        switch (head.prefix(3).lowercased(), head.first) {
        // Before the `r` of a refund, which `rimborso` starts with too.
        case _ where word != nil:
            kind = word?.kind ?? .expense
            all.removeFirst()
            // A sign after the word is no part of the amount.
            if let next = all.first.map({ text[$0] }), Self.isSigned(next) { glued = next.dropFirst() }
        case ("tw>", _), ("tf>", _):
            kind = head.prefix(3).lowercased() == "tw>" ? .transferWallet : .transferFlow
            glued = head.dropFirst(3)
        case (_, "-"):
            kind = .expense
            glued = head.dropFirst()
        case (_, "+"):
            kind = .income
            glued = head.dropFirst()
        // `rent` is no refund of «ent»: a word that is not an amount yet.
        case (_, "r"), (_, "R"):
            let rest = head.dropFirst()
            if rest.first?.isLetter == true {
                kind = .expense
            } else {
                kind = .refund
                glued = rest
            }
        default:
            kind = .expense
        }
        if let glued {
            all.removeFirst()
            if !glued.isEmpty { all.insert(glued.startIndex..<glued.endIndex, at: 0) }
        }
        amount = all.first.map { String(text[$0]) }
        words = Self.read(all.dropFirst(), of: text, as: kind)
    }

    /// Something that may be an amount is there. Until then a field picked
    /// would take the amount's place, which the grammar wants first.
    var hasAmount: Bool { amount?.contains(where: \.isNumber) ?? false }

    /// What the line says for `field`, without its symbol; `nil` when it says
    /// nothing.
    func value(of field: Field) -> String? {
        guard let word = word(of: field) else { return nil }
        return String(field == .date ? text[word.range] : text[word.range].dropFirst())
    }

    /// The field whose symbol is the last word, with nothing after it yet.
    var unfinishedField: Field? {
        guard let last = words.last else { return nil }
        let symbol = text[last.range]
        return kind.fields.first { $0 != .date && self.symbol(of: $0) == symbol }
    }

    /// The symbol `field` is typed with; none for a day.
    func symbol(of field: Field) -> String {
        switch field {
        case .category: "#"
        case .wallet: "@"
        case .flow: ">"
        case .person: "!"
        case .from, .to: kind == .transferFlow ? ">" : "@"
        case .date: ""
        }
    }

    // MARK: - Edits

    /// The line with `value`, one word without its symbol, for `field`: in
    /// the place of the one it had, or of a symbol just typed, or at the end.
    /// `nil` takes it off the line. The space left after it keeps what is
    /// typed next a word of its own.
    func setting(_ field: Field, to value: String?) -> String {
        guard kind.fields.contains(field) else { return text }
        let old = word(of: field)?.range
        guard let value else {
            guard let old else { return text }
            // With the spaces before it.
            let before = text[..<old.lowerBound].trimmingSuffix(while: \.isWhitespace)
            return before + String(text[old.upperBound...])
        }
        // The second end of a transfer is the second one typed.
        if field == .to, word(of: .from) == nil { return text }
        let word = symbol(of: field) + value
        if let old = old ?? bareSymbol(of: field) {
            let after = text[old.upperBound...]
            return text[..<old.lowerBound] + word + (after.isEmpty ? " " : String(after))
        }
        return text.trimmingSuffix(while: \.isWhitespace) + " " + word + " "
    }

    /// The line as `kind`: its prefix or its word changed, and what the new kind refuses
    /// left out. A transfer's first end is an entry's wallet or flow.
    func setting(_ kind: Kind) -> String {
        guard kind != self.kind else { return text }
        let isTransfer = kind == .transferWallet || kind == .transferFlow
        let kept = words.filter { word in
            guard let field = word.field else { return true }
            switch field {
            case .date: return true
            case .category, .person: return !isTransfer
            case .wallet: return kind != .transferFlow
            case .flow: return kind != .transferWallet
            case .from: return !isTransfer
            case .to: return false
            }
        }
        let rest = ([amount].compactMap(\.self) + kept.map { String(text[$0.range]) }).joined(separator: " ")
        let isOpen = text.last?.isWhitespace == true && !rest.isEmpty
        let word = wordLanguage.flatMap { kind.words(in: $0).first }
        return (word.map { "\($0) " } ?? kind.prefix) + rest + (isOpen ? " " : "")
    }

    // MARK: - Reading

    /// The kind the first word names, when an amount follows or nothing does
    /// yet: before anything else the core takes it for no kind.
    private static func kindWord(
        at ranges: [Range<String.Index>], in text: String
    ) -> (kind: Kind, language: WordLanguage)? {
        let line = ranges.prefix(3).map { text[$0] }
        guard let head = line.first?.lowercased() else { return nil }
        var next = line.count > 1 ? line[1] : nil
        if let signed = next, isSigned(signed) {
            next = signed.count > 1 ? signed.dropFirst() : line.count > 2 ? line[2] : nil
        }
        if let start = next?.first, !start.isNumber, start != ",", start != "." { return nil }
        for language in WordLanguage.allCases {
            if let kind = Kind.allCases.first(where: { $0.words(in: language).contains(head) }) {
                return (kind, language)
            }
        }
        return nil
    }

    private static func isSigned(_ word: Substring) -> Bool { word.first == "+" || word.first == "-" }

    private func word(of field: Field) -> Word? { words.first { $0.field == field } }

    /// The symbol of `field` typed last, with nothing after it yet.
    private func bareSymbol(of field: Field) -> Range<String.Index>? {
        guard field != .date, let last = words.last, text[last.range] == symbol(of: field) else { return nil }
        return last.range
    }

    private static func wordRanges(in text: Substring) -> [Range<String.Index>] {
        text.split(whereSeparator: \.isWhitespace).map { $0.startIndex..<$0.endIndex }
    }

    private static func read(_ ranges: ArraySlice<Range<String.Index>>, of text: String, as kind: Kind) -> [Word] {
        var ends: [Field] = [.from, .to]
        return ranges.map { range in
            let field: Field? = switch (part(text[range]), kind) {
            case (.note, _): nil
            case (.date, _): .date
            case (.wallet, .transferWallet), (.flow, .transferFlow):
                ends.isEmpty ? nil : ends.removeFirst()
            case (.category, _): .category
            case (.wallet, _): .wallet
            case (.flow, _): .flow
            case (.person, _): .person
            }
            return Word(range: range, field: field)
        }
    }

    /// Asked to the core with an amount before it, so its rules for a symbol
    /// and for a day are not written twice. A day that does not exist is
    /// still one: picking another takes its place.
    private static func part(_ word: Substring) -> Part {
        do {
            guard case .entry(_, _, _, let category, let wallet, let flow, let date, let person) =
                try parseQuickAdd(input: "1 \(word)", currency: .eur)
            else { return .note }
            if category != nil { return .category }
            if wallet != nil { return .wallet }
            if flow != nil { return .flow }
            if person != nil { return .person }
            return date == nil ? .note : .date
        } catch QuickAddError.InvalidDate {
            return .date
        } catch {
            return .note
        }
    }
}

private extension StringProtocol {
    /// The text without the characters at its end that match.
    func trimmingSuffix(while matches: (Character) -> Bool) -> String {
        guard let last = lastIndex(where: { !matches($0) }) else { return "" }
        return String(self[...last])
    }
}

// MARK: - The words a name is written with

extension QuickAddLine {
    /// One word that `@`, `>` or `!` finds `name` by among `names`, which is
    /// how the line takes a name with spaces in it; `nil` when no word of it
    /// is its alone.
    static func word(for name: String, among names: [String]) -> String? {
        let parts = name.split(whereSeparator: \.isWhitespace).map(String.init)
        // The longest first: it says the most.
        return parts.sorted { $0.count > $1.count }.first { match($0, among: names) == name }
    }

    /// The name `text` finds, as the core looks for it (`resolve_name`):
    /// exact, then the only one it starts, then the only one it is in.
    static func match(_ text: String, among names: [String]) -> String? {
        let needle = text.lowercased()
        guard !needle.isEmpty else { return nil }
        let folded = names.map { (name: $0, key: $0.lowercased()) }
        for matches in [
            folded.filter { $0.key == needle },
            folded.filter { $0.key.hasPrefix(needle) },
            folded.filter { $0.key.contains(needle) },
        ] where !matches.isEmpty {
            return matches.count == 1 ? matches[0].name : nil
        }
        return nil
    }

    /// `name` as `#` takes it: the core reads a dash as the space between two
    /// words, so `#Spesa-casa` is the category «Spesa casa».
    static func categoryWord(for name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// `day` as the line takes it, in the fewest characters: `today`,
    /// `yesterday`, the day and the month, and the year when those two alone
    /// would mean another one.
    static func dateWord(for day: NaiveDate, today: NaiveDate) -> String {
        if day == today { return String(localized: "today") }
        if day == (try? resolveDateSpec(spec: .yesterday, today: today)) { return String(localized: "yesterday") }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return day }
        let short = "\(parts[2])/\(parts[1])"
        let spec = DateSpec.dayMonth(day: UInt8(clamping: parts[2]), month: UInt8(clamping: parts[1]))
        return (try? resolveDateSpec(spec: spec, today: today)) == day ? short : "\(short)/\(parts[0])"
    }
}
