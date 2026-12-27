import Foundation
import SparagneCore

/// The text in the cells of the category row being edited, and the diff it implies.
struct CategoryDraft: Equatable {
    var name: String = ""
    /// The aliases as one comma-separated line, which is how the column reads.
    var aliases: String = ""

    init(name: String = "", aliases: [String] = []) {
        self.name = name
        self.aliases = aliases.joined(separator: ", ")
    }

    /// Only active, non-system rows open for editing: the core refuses to
    /// rename or archive a system category, and an archived one is restored
    /// from the menu, not retyped.
    static func isEditable(_ category: CategoryView) -> Bool {
        !category.isSystem && !category.archived
    }

    /// The name the empty line would create, or nil when it is blank: ↩ on an
    /// empty line does nothing.
    static func creation(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The aliases as typed: split on commas, trimmed, empties dropped, and
    /// one entry per name whatever the case, since the core would refuse the
    /// second "casa" anyway.
    var aliasList: [String] {
        var seen = Set<String>()
        return aliases
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The new name to send, or nil when it did not change. An emptied cell
    /// leaves the name alone, the way the ledger's emptied amount does:
    /// clearing a cell is not a way to say "no name".
    func rename(from current: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != current else { return nil }
        return trimmed
    }

    /// The alias commands the line implies, against the aliases the category
    /// has now: removals first so a name freed on one line can be taken again
    /// on the same commit. Case and spacing alone are not a change.
    func aliasChanges(from current: [String]) -> (removed: [String], added: [String]) {
        let typed = aliasList
        let typedKeys = Set(typed.map { $0.lowercased() })
        let currentKeys = Set(current.map { $0.lowercased() })
        return (
            removed: current.filter { !typedKeys.contains($0.lowercased()) },
            added: typed.filter { !currentKeys.contains($0.lowercased()) }
        )
    }
}
