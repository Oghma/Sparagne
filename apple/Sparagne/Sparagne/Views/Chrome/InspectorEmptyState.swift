import SwiftUI

/// An inspector with nothing to show: what is missing, what it is for, and the button that makes the first one.
struct InspectorEmptyState<Actions: View>: View {
    let title: String
    let text: String
    /// Nothing for a vault only read.
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Face.ui(16, .semibold))
                .foregroundStyle(Ink.text)
            Text(text)
                .font(Face.row)
                .foregroundStyle(Ink.text3)
                .fixedSize(horizontal: false, vertical: true)
            actions
                .buttonStyle(.chrome())
                .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Ink.bg)
    }
}
