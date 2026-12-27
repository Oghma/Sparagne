import AppKit
import SwiftUI

/// The part of Settings that is about this Mac rather than the account: how
/// large the text is, whether it notifies what is due, and its own backups.
struct AppSettingsView: View {
    @Bindable private var display = DisplaySettings.shared
    private let reminders = DueReminders.shared
    private let backups = AutomaticBackups.shared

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

            FormGroup(String(localized: "Backups")) {
                FormRow(String(localized: "Automatic backup")) {
                    HStack(spacing: 8) {
                        FormSwitch(label: String(localized: "Automatic backup"), isOn: backups.isOn) { on in
                            Task { await backups.setOn(on) }
                        }
                        Spacer(minLength: 8)
                        if backups.last != nil, let folder = backups.folder {
                            Button(String(localized: "Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                            .buttonStyle(.chrome(.bordered, small: true))
                        }
                    }
                }
                if let last = backups.last {
                    FormValueRow(String(localized: "Last one"), value: RecurringDayText.full(last))
                }
                FormNote(String(localized: "Once a week Sparagne copies the database into its own folder and keeps the last four copies: File \u{25B8} Restore from Backup\u{2026} opens there. They are on this Mac: for a copy elsewhere, use Back Up Database\u{2026}"))
                if let failure = backups.failure {
                    FormNote(
                        String(localized: "The last automatic backup did not go through."),
                        tone: .warning,
                        detail: failure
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
