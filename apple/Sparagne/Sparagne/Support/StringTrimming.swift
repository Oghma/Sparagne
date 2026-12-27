import Foundation

nonisolated extension String {
    /// The text without the spaces and line breaks around it.
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether there is nothing but spaces and line breaks.
    var isBlank: Bool { trimmed.isEmpty }
}
