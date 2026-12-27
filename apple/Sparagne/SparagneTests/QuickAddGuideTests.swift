import SparagneCore
import Testing

@testable import Sparagne

/// The cheat sheet of the quick-add line and the Help page, held to the
/// grammar and the menus they describe.
struct QuickAddGuideTests {
    @Test("Every example is a line the core reads, using the marker it stands for")
    func examplesParse() throws {
        for rule in QuickAddGuide.rules {
            let line = try parseQuickAdd(input: rule.example, currency: .eur)
            switch (rule.marker, line) {
            case ("-", .entry(let kind, _, _, _, _, _, _, _)): #expect(kind == .expense)
            case ("+", .entry(let kind, _, _, _, _, _, _, _)): #expect(kind == .income)
            case ("r", .entry(let kind, _, _, _, _, _, _, _)): #expect(kind == .refund)
            case ("#", .entry(_, _, _, let category, _, _, _, _)): #expect(category != nil)
            case ("@", .entry(_, _, _, _, let wallet, _, _, _)): #expect(wallet != nil)
            case (">", .entry(_, _, _, _, _, let flow, _, _)): #expect(flow != nil)
            case ("5/9", .entry(_, _, _, _, _, _, let date, _)): #expect(date != nil)
            case ("!", .entry(_, _, _, _, _, _, _, let person)): #expect(person != nil)
            case ("tw>", .transferWallet): break
            case ("tf>", .transferFlow): break
            default: Issue.record("\(rule.marker): “\(rule.example)” reads as \(line)")
            }
        }
    }

    @Test("The word beside a marker reads as the marker does, and every word taken is in the notes")
    func wordsParse() throws {
        let rules = QuickAddGuide.rules.filter { $0.word != nil }
        #expect(rules.map(\.marker) == ["-", "+", "r"])
        for rule in rules {
            let word = try #require(rule.word)
            let typed = try parseQuickAdd(input: "\(word) 20 pizza #a @b", currency: .eur)
            #expect(try typed == parseQuickAdd(input: "\(rule.marker)20 pizza #a @b", currency: .eur), "\(word)")
        }
        for language in QuickAddLine.WordLanguage.allCases {
            for word in QuickAddLine.Kind.allCases.flatMap({ $0.words(in: language) }) {
                #expect(QuickAddGuide.notes.contains { $0.contains(word) }, "\(word)")
            }
        }
    }

    @Test("The days the guide names are days to the core, whatever the app's language")
    func daysParse() throws {
        for day in ["5/9", "5/9/2026", "2026-09-05", "yesterday", "ieri", "-3d"] {
            guard case .entry(_, _, let note, _, _, _, let date, _) = try parseQuickAdd(input: "10 \(day)", currency: .eur) else {
                Issue.record("\(day) is no entry")
                continue
            }
            #expect(date != nil && note == nil, "\(day)")
        }
    }

    @Test("The Help page lists every menu shortcut and every tab, each key once")
    func helpKeys() {
        let menus = HelpKey.menus.map(\.keys)
        #expect(AppShortcut.allCases.allSatisfy { menus.contains($0.symbols) })
        #expect(LedgerTab.allCases.allSatisfy { menus.contains("⌘\($0.shortcut)") })
        #expect(Set(menus).count == menus.count)
        #expect(Set(HelpKey.ledger.map(\.keys)).count == HelpKey.ledger.count)
    }
}
