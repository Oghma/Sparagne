import Foundation
import SparagneCore

/// Why an owners list cannot be saved.
enum OwnersDraftError: DraftError, Equatable, Sendable {
    /// No row, or more than the core takes (8).
    case count
    /// A row without a person, or a person twice.
    case person
    /// A percentage that does not read, or is not above zero.
    case percent
    /// The percentages do not make 100%.
    case sum

    var faultyField: Never? { nil }

    /// What is wrong with an owners list, in the sheets' words.
    var message: String {
        switch self {
        case .count: String(localized: "A home or a loan has from 1 to 8 owners")
        case .person: String(localized: "Choose each owner once")
        case .percent: String(localized: "Type each share in percent, like 33,33")
        case .sum: String(localized: "The shares must make 100%")
        }
    }
}

/// «Intestato a» as typed, shared by the home and the loan sheets: one row
/// per person with a percentage (two decimals), read into basis points.
/// The complement while typing is `OwnersField`'s; the draft only reads the
/// rows and says what is wrong with them, in the order the core checks.
struct OwnersDraft: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var id = UUID()
        /// One of `AppStore.assignablePeople`.
        var person: String
        /// The percentage as typed, decimal comma or point.
        var percent: String
    }

    var rows: [Row] = []

    /// The core takes at most eight owners.
    static let maxOwners = 8
    /// 100%, in basis points.
    static let full: UInt32 = 10_000

    /// One person at 100%.
    init(person: String = "") {
        rows = [Row(person: person, percent: "100")]
    }

    /// The saved owners, as they are, in percent: `5_000` is `"50"`,
    /// `3_334` is `"33,34"`.
    init(owners: [OwnerShare]) {
        rows = owners.map { Row(person: $0.person, percent: Self.percentText($0.shareBp)) }
    }

    /// The list the core takes, or why not: 1 to 8 rows, each with its own
    /// person, each share above zero with at most two decimals, summing to
    /// exactly 100%.
    func shares() -> Result<[OwnerShare], OwnersDraftError> {
        guard (1...Self.maxOwners).contains(rows.count) else { return .failure(.count) }
        let people = rows.map { $0.person.trimmed }
        guard !people.contains(where: \.isEmpty), Set(people).count == people.count else { return .failure(.person) }
        var shares: [OwnerShare] = []
        for (person, row) in zip(people, rows) {
            guard let bp = Self.basisPoints(row.percent), bp > 0 else { return .failure(.percent) }
            shares.append(OwnerShare(person: person, shareBp: bp))
        }
        guard shares.reduce(0, { $0 + $1.shareBp }) == Self.full else { return .failure(.sum) }
        return .success(shares)
    }

    /// `"50"`, `"33,33"` or `"12.5 %"` in basis points; `nil` past two
    /// decimals or above 100%.
    static func basisPoints(_ text: String) -> UInt32? {
        FixedPoint.parse(text, decimals: 2, maxWholeDigits: 3).flatMap { $0 <= full ? $0 : nil }
    }

    /// `5_000` → `"50"`, `3_334` → `"33,34"`, `2_180` → `"21,8"`: a share
    /// as it is typed, the decimal comma, no trailing zero.
    static func percentText(_ bp: UInt32) -> String {
        FixedPoint.text(bp, decimals: 2)
    }
}
