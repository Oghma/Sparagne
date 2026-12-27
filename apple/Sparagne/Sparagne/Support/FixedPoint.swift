import Foundation

/// A percentage as typed, held as a whole number of its smallest unit: basis
/// points with two decimals, millionths of the whole with four.
nonisolated enum FixedPoint {
    /// `"12,5"`, `"12.5"` or `"12,5 %"` in units of `decimals` digits, with
    /// two of them 1250; `nil` for anything that is not a number with at most
    /// `maxWholeDigits` digits before the separator and `decimals` after it.
    /// Either separator is the decimal one: a percentage has no thousands.
    ///
    /// `maxWholeDigits` and `decimals` make nine at most, which a `UInt32`
    /// always holds.
    static func parse(_ text: String, decimals: Int, maxWholeDigits: Int) -> UInt32? {
        var number = text.trimmingCharacters(in: .whitespaces)
        if number.hasSuffix("%") {
            number.removeLast()
            number = number.trimmingCharacters(in: .whitespaces)
        }
        let parts = number.replacingOccurrences(of: ",", with: ".")
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { String($0) }
        guard parts.count <= 2 else { return nil }
        let whole = parts[0]
        let fraction = parts.count == 2 ? parts[1] : ""
        guard !whole.isEmpty || !fraction.isEmpty, isDigits(whole), isDigits(fraction),
              whole.count <= maxWholeDigits, fraction.count <= decimals
        else { return nil }
        // The digits of both, the fraction filled up to `decimals`, are the
        // number of units.
        return UInt32(whole + fraction + String(repeating: "0", count: decimals - fraction.count))
    }

    /// `1250` with two decimals → `"12,5"`, `1000` → `"10"`: the window's
    /// decimal comma, no trailing zeros.
    static func text(_ value: UInt32, decimals: Int) -> String {
        var digits = String(value)
        if digits.count <= decimals {
            digits = String(repeating: "0", count: decimals + 1 - digits.count) + digits
        }
        let whole = String(digits.dropLast(decimals))
        var fraction = String(digits.suffix(decimals))
        while fraction.hasSuffix("0") { fraction.removeLast() }
        return fraction.isEmpty ? whole : "\(whole),\(fraction)"
    }

    private static func isDigits(_ text: String) -> Bool {
        text.allSatisfy { ("0"..."9").contains($0) }
    }
}
