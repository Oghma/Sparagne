import SwiftUI

/// The part of Settings that is about this Mac rather than the account: how
/// large the text is, and whether it notifies what is due.
struct AppSettingsView: View {
    @Bindable private var display = DisplaySettings.shared
    private let reminders = DueReminders.shared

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

            FormGroup(String(localized: "Reminders")) {
                FormRow(String(localized: "Notifications")) {
                    FormSwitch(label: String(localized: "Notifications"), isOn: reminders.isOn) { on in
                        Task { await reminders.setOn(on) }
                    }
                }
                FormNote(String(localized: "Once a day at most, when a recurring entry or an allocation falls due while Sparagne is open in the background. The Dock icon always shows how many are waiting."))
                if reminders.isRefused {
                    FormNote(
                        String(localized: "macOS does not let Sparagne notify you: allow it in System Settings, under Notifications."),
                        tone: .warning
                    )
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(width: Metrics.scaled(460), alignment: .topLeading)
        .environment(\.formMetrics, .sheet)
    }
}
