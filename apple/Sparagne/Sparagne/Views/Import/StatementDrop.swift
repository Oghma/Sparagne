import SwiftUI

/// Takes a statement dragged from the Finder, with an amber outline while a file is over it.
struct StatementDrop: ViewModifier {
    /// `false` where nothing can be imported: a vault only read, or a page
    /// of the import past the choice of the file.
    let isEnabled: Bool
    let open: (URL) -> Void

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { (urls: [URL], _: CGPoint) -> Bool in
                guard isEnabled, let url = urls.first(where: { StatementDrop.accepts($0) }) else { return false }
                open(url)
                return true
            } isTargeted: { targeted in
                isTargeted = targeted
            }
            .overlay {
                if isTargeted, isEnabled {
                    Rectangle()
                        .strokeBorder(Ink.accent.opacity(0.6), lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    /// A file with one of the extensions banks give their exports. A link
    /// dragged from a browser is a URL too, and no statement.
    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && ["csv", "tsv", "txt"].contains(url.pathExtension.lowercased())
    }
}
