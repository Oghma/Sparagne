import Foundation
import SparagneCore

/// When the ⌘K panel asks the core for a category.
enum QuickAddSummary {
    /// The note worth asking the core a category for: an entry's, when the
    /// line has no `#category` of its own, without a `#` just typed at its
    /// end. `nil` for a transfer, which has no category, and for a line that
    /// already says one.
    static func noteWithoutCategory(_ parsed: QuickAdd) -> String? {
        guard case .entry(_, _, let note?, let category, _, _, _, _) = parsed, category?.isEmpty ?? true else {
            return nil
        }
        let words = note == "#" || note.hasSuffix(" #") ? note.dropLast() : note[...]
        let trimmed = String(words).trimmed
        return trimmed.isEmpty ? nil : trimmed
    }
}
