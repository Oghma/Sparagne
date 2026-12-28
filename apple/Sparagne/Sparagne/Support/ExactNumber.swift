import Foundation
import SparagneCore

/// The core's `ExactDecimal` on this side: a quantity or a price kept as
/// digits, `"0.12345678"`, never as a `Double`.
nonisolated enum ExactNumber {
    /// The digits the core keeps after the point, and at most before it.
    private static let digits = 12
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// `value` as the core reads it, rounded to its twelve decimals; `nil`
    /// when it is negative or too large.
    static func text(_ value: Decimal) -> ExactDecimal? {
        guard value.isFinite, value >= 0 else { return nil }
        var value = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, digits, .plain)
        guard rounded < 1_000_000_000_000 else { return nil }
        return "\(rounded)"
    }

    /// A price a service quotes in binary fractions written out
    /// (`142.3800048828125`): what comes after the fourth decimal is noise,
    /// but for something worth under a euro.
    static func quoted(_ price: Decimal) -> ExactDecimal? {
        guard price > 0 else { return nil }
        var price = price
        var rounded = Decimal()
        NSDecimalRound(&rounded, &price, price < 1 ? 8 : 4, .plain)
        return rounded > 0 ? text(rounded) : nil
    }

    static func value(_ exact: ExactDecimal) -> Decimal {
        Decimal(string: exact, locale: posix) ?? 0
    }

    /// What `quantity` is worth at `price` each, in cents, half a cent up:
    /// the core's own rounding, for a figure shown before it is saved.
    static func cents(_ quantity: ExactDecimal, at price: ExactDecimal) -> Int64? {
        cents(value(quantity) * value(price))
    }

    static func cents(_ amount: Decimal) -> Int64? {
        var amount = amount * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &amount, 0, .plain)
        return Int64("\(rounded)")
    }

    /// What one cost when `quantity` of them cost `cents`: the core's own
    /// rounding, to the twelfth decimal.
    static func each(_ cents: Int64, of quantity: ExactDecimal) -> ExactDecimal? {
        let quantity = value(quantity)
        guard quantity > 0 else { return nil }
        return text(Decimal(cents) / 100 / quantity)
    }

    /// How many `cents` buy at `price` each, what is past the `decimals`th
    /// decimal left out: a broker gives no more than was paid for.
    static func bought(with cents: Int64, at price: ExactDecimal, decimals: Int) -> ExactDecimal? {
        let price = value(price)
        guard price > 0, cents > 0 else { return nil }
        var quantity = Decimal(cents) / 100 / price
        var cut = Decimal()
        NSDecimalRound(&cut, &quantity, decimals, .down)
        return cut > 0 ? text(cut) : nil
    }

    // MARK: - Typed

    /// `"0,25"`, `"0.25"` or `"1.234,5"` as the core reads it; `nil` when it
    /// is no number the core can keep exactly.
    ///
    /// A single dot is the decimal point in a quantity (`1.234` shares), and
    /// a thousands' one in a price where the app's amounts have it so
    /// (`60.000`), unless nothing but a zero comes before it.
    static func parse(_ typed: String, isPrice: Bool = false) -> ExactDecimal? {
        var text = typed.trimmed
        let dots = text.split(separator: ".", omittingEmptySubsequences: false)
        if text.contains(",") {
            text = text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        } else if dots.count > 2 || (isPrice && dots.count == 2 && dots[1].count == 3 && !dots[0].hasPrefix("0")) {
            guard dots.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
            text = dots.joined()
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }),
              parts.count == 1 || parts[1].count <= digits
        else { return nil }
        return Decimal(string: text, locale: posix).flatMap(Self.text)
    }

    // MARK: - Shown

    /// `"1.234,5"`: a quantity, every digit of it.
    static func shown(_ exact: ExactDecimal) -> String {
        joined(exact, grouped: true, atLeast: 0)
    }

    /// `"60.000,00"`: a price, with its cents and what comes after them.
    static func shownPrice(_ exact: ExactDecimal) -> String {
        joined(exact, grouped: true, atLeast: 2)
    }

    /// `"1234,5"`: for a field, which `parse` reads back.
    static func editable(_ exact: ExactDecimal) -> String {
        joined(exact, grouped: false, atLeast: 0)
    }

    private static func joined(_ exact: ExactDecimal, grouped: Bool, atLeast decimals: Int) -> String {
        let parts = exact.split(separator: ".").map(String.init)
        var whole = parts.first ?? "0"
        var fraction = parts.count > 1 ? parts[1] : ""
        while fraction.count < decimals { fraction += "0" }
        if grouped {
            var index = whole.count - 3
            while index > 0 {
                whole.insert(".", at: whole.index(whole.startIndex, offsetBy: index))
                index -= 3
            }
        }
        return fraction.isEmpty ? whole : "\(whole),\(fraction)"
    }
}
