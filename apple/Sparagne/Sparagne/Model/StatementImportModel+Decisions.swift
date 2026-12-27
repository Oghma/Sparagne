import Foundation
import SparagneCore

/// Which rows of the review ask something of the user, so that it can open
/// on those alone and count the others.
extension StatementImportModel {
    /// The review's rows by what they ask.
    struct ReviewSplit: Equatable {
        /// `needsDecision`.
        var toDecide = 0
        /// New rows the import writes as they are.
        var ready = 0
        /// The ready ones that take a category and have none.
        var uncategorized = 0
        /// Rows nothing is written for: already imported, skipped, ticked off.
        var leftOut = 0
    }

    /// Whether the core left something for the user to settle about a row: a
    /// transaction it matched, a transfer without its other wallet or its
    /// other half, a value it cannot read, a plan a sync changed. A row
    /// stays one once the user has settled it here, or it would vanish from
    /// under the pointer; one a rule was made from too, as the rule's
    /// popover hangs from it.
    func needsDecision(_ row: StatementRow) -> Bool {
        if changedLines.contains(row.line) || ruledLines.contains(row.line) { return true }
        if editedActions[row.line] != nil || matchDecisions[row.line] != nil { return true }
        return switch row.status {
        case .invalid: true
        case .new: Self.isFlagged(row) || Self.isUnpairedHalf(row)
        case .possibleDuplicate, .matchedTransfer: true
        case .skipped(let code, _): code == "needs_wallet"
        case .alreadyImported: false
        }
    }

    /// The rows the review lists, in the file's order.
    var reviewRows: [StatementRow] {
        let rows = preview?.rows ?? []
        return showsEveryRow ? rows : rows.filter(needsDecision)
    }

    var reviewSplit: ReviewSplit {
        var split = ReviewSplit()
        for row in preview?.rows ?? [] {
            if needsDecision(row) {
                split.toDecide += 1
            } else if row.status == .new, isIncluded(row.line) {
                split.ready += 1
                if Self.takesCategory(row), categoryText(for: row).isBlank { split.uncategorized += 1 }
            } else {
                split.leftOut += 1
            }
        }
        return split
    }

    /// Half of a move between two accounts whose other half the file does
    /// not hold, imported as what its type says.
    nonisolated static func isUnpairedHalf(_ row: StatementRow) -> Bool {
        row.transferLeg && row.pairedLine == nil && (row.status == .new || isFlagged(row))
    }
}
