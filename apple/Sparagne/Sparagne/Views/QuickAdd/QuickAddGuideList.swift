import SwiftUI

/// The quick-add grammar, a line for each marker (`QuickAddGuide`): under the
/// ⌘K field when its `?` is on, and in the Help page.
struct QuickAddGuideList: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(QuickAddGuide.rules) { rule in
                    GridRow {
                        KeyCap(text: rule.marker)
                        Text(rule.meaning)
                            .foregroundStyle(Ink.text2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: rule.example)
                            .foregroundStyle(Ink.text)
                            .fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(Face.row)
            ForEach(QuickAddGuide.notes, id: \.self) { note in
                Text(note)
                    .font(Face.footnote)
                    .foregroundStyle(Ink.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
