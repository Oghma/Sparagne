import Foundation
import Testing

@testable import Sparagne

/// Quantities and prices as typed, shown and multiplied, never through a
/// `Double`.
struct ExactNumberTests {
    @Test("A quantity reads with either separator, a lone dot being the decimal one", arguments: [
        ("12", "12"), ("0,25", "0.25"), ("0.12345678", "0.12345678"), ("1.234", "1.234"), ("1.234,5", "1234.5"),
        ("1.234.567", "1234567"), (" 007,50 ", "7.5"), ("0,000000000001", "0.000000000001"), ("0", "0"),
    ])
    func quantity(typed: String, exact: String) {
        #expect(ExactNumber.parse(typed) == exact)
    }

    @Test("In a price a dot before three digits groups the thousands, as in every amount", arguments: [
        ("60.000", "60000"), ("1.234,56", "1234.56"), ("98.42", "98.42"), ("0.125", "0.125"), ("0,00000834", "0.00000834"),
    ])
    func price(typed: String, exact: String) {
        #expect(ExactNumber.parse(typed, isPrice: true) == exact)
    }

    @Test("Anything else is refused, and so is a digit the core would drop", arguments: [
        "", " ", ",", "5,", ",5", "-1", "+1", "1e3", "1,2,3", "1.23.456", "abc", "12 €", "0,0000000000001", "1000000000000",
    ])
    func refused(typed: String) {
        #expect(ExactNumber.parse(typed) == nil)
    }

    @Test("A number is shown with every digit it has, and a field reads back what it shows")
    func shown() {
        #expect(ExactNumber.shown("1234567.12345678") == "1.234.567,12345678")
        #expect(ExactNumber.shown("100") == "100")
        #expect(ExactNumber.shownPrice("60000") == "60.000,00")
        #expect(ExactNumber.shownPrice("0.00000834") == "0,00000834")
        for exact in ["60000", "1234.5", "0.00000834", "999999999999.999999999999"] {
            #expect(ExactNumber.parse(ExactNumber.editable(exact), isPrice: true) == exact)
            #expect(ExactNumber.parse(ExactNumber.editable(exact)) == exact)
        }
    }

    @Test("A value rounds half a cent up, as the core does")
    func cents() throws {
        #expect(ExactNumber.cents("0.25", at: "60000") == 1_500_000)
        #expect(ExactNumber.cents("0.12345678", at: "81234.56") == 1_002_896)
        #expect(ExactNumber.cents("1", at: "0.005") == 1)
        #expect(ExactNumber.cents("1000000000", at: "0.00000834") == 834_000)
        #expect(ExactNumber.text(-1) == nil)
        #expect(ExactNumber.text(try #require(Decimal(string: "1e-12"))) == "0.000000000001")
        #expect(ExactNumber.text(Decimal(1) / Decimal(3)) == "0.333333333333")
    }
}
