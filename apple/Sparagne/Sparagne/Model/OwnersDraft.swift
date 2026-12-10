import Foundation
import SparagneCore

/// Why an owners list cannot be saved.
enum OwnersDraftError: Error, Equatable, Sendable {
    /// No row, or more than the core takes (8).
    case count
    /// A row without a person, or a person twice.
    case person
    /// A percentage that does not read, or is not above zero.
    case percent
    /// The percentages do not make 100%.
    case sum
}

/// «Intestato a» as typed, shared by the home and the loan sheets: one row
/// per person with a percentage (two decimals), read into basis points.
/// With two people editing one sets the other to the complement; with three
/// or more the last row is the complement.
///
/// Placeholder: the rules above are not written yet.
struct OwnersDraft: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var id = UUID()
        /// One of `AppStore.assignablePeople`.
        var person: String
        /// The percentage as typed, decimal comma or point.
        var percent: String
    }

    var rows: [Row] = []

    /// One person at 100%.
    init(person: String = "") {
        rows = [Row(person: person, percent: "100")]
    }

    /// The saved owners, as they are.
    init(owners: [OwnerShare]) {
        rows = owners.map { Row(person: $0.person, percent: String($0.shareBp)) }
    }

    /// The list the core takes, or why not.
    func shares() -> Result<[OwnerShare], OwnersDraftError> {
        .failure(.sum)
    }
}
