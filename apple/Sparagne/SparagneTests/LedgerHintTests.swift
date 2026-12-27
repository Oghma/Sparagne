import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// What the Mastro's tooltips say can be typed (`LedgerHint`), read by the
/// cells' own parsers: an example that stopped working fails here.
struct LedgerHintTests {
    @Test("Every day the DATA hint gives as an example is a day the cell reads")
    func dates() throws {
        let hint = LedgerHint.cell(.date)
        let month = MonthKey(year: 2026, month: 3)
        let today = try #require(CoreDate.localDay("2026-03-02"))
        for (example, wanted) in [
            ("29", "2026-03-29"), ("29/8", "2026-08-29"), ("29/8/2026", "2026-08-29"), ("-3d", "2026-02-27"),
            (String(localized: "yesterday"), "2026-03-01"),
        ] {
            #expect(hint.contains(example))
            let day = try #require(LedgerDate.parseDay(example, in: month, today: today))
            #expect(CoreDate.day(day) == wanted, "\(example)")
        }
    }

    @Test("The signs the IMPORTO hint names are the ones the cell reads, and its amounts parse")
    func amounts() throws {
        let hint = LedgerHint.cell(.amount)
        #expect(hint.contains("+") && hint.contains("- ") && hint.contains("r20") && hint.contains("12,50"))
        #expect(KindChange.sign(of: "+20").kind == .income)
        #expect(KindChange.sign(of: "-20").kind == .expense)
        let refund = KindChange.sign(of: "r20")
        #expect(refund.kind == .refund)
        #expect(try MoneyInput.parse(refund.number, currency: .eur) == 2_000)
        #expect(try MoneyInput.parse("12,50", currency: .eur) == 1_250)
    }

    @Test("A transfer's cells do not promise what only an entry takes")
    func transfers() {
        for kind in [TransactionKind.transferWallet, .transferFlow] {
            #expect(!LedgerHint.cell(.amount, of: kind).contains("r20"))
            #expect(LedgerHint.cell(.category, of: kind) != LedgerHint.cell(.category))
            #expect(LedgerHint.cell(.person, of: kind) != LedgerHint.cell(.person))
            #expect(LedgerHint.cell(.date, of: kind) == LedgerHint.cell(.date))
            #expect(LedgerHint.cell(.flow, of: kind) != LedgerHint.cell(.wallet, of: kind))
        }
        #expect(LedgerHint.cell(.amount, of: .refund) == LedgerHint.cell(.amount))
    }

    @Test("A heading says what to type only in a vault that may be written")
    func headings() {
        for field in RowField.allCases {
            let readOnly = LedgerHint.heading(field, editable: false)
            let editable = LedgerHint.heading(field, editable: true)
            #expect(!readOnly.contains(LedgerHint.cell(field)))
            #expect(editable == "\(readOnly) \(LedgerHint.cell(field))")
        }
    }
}
