import SwiftUI

/// The part of Settings that is about this Mac rather than the account: how
/// large the text is.
struct AppSettingsView: View {
    @Bindable private var display = DisplaySettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            FormGroup(String(localized: "Appearance")) {
                FormRow(String(localized: "Text size")) {
                    FormPicker(
                        label: String(localized: "Text size"),
                        selection: $display.textSize,
                        options: TextSize.allCases,
                        title: { $0.label }
                    )
                    .frame(width: Metrics.scaled(160))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(width: Metrics.scaled(460), alignment: .topLeading)
        .environment(\.formMetrics, .sheet)
    }
}
