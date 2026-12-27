import SwiftUI
import SparagneCore

/// The Riepilogo of a vault with no activity yet: what to start from, each step with the button that does it.
struct FirstStepsCard: View {
    let store: AppStore
    /// `nil` in a demo database, which has no server to connect.
    let engine: SyncEngine?

    @Environment(\.openSettings) private var openSettings
    @Environment(WindowCommands.self) private var commands

    var body: some View {
        let steps = FirstStep.list(
            hasFlows: store.flows.contains { !$0.isUnallocated },
            isLoggedIn: engine?.isLoggedIn
        )
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(title: String(localized: "First steps"))
            ForEach(steps) { step in
                Hairline()
                row(step)
            }
        }
        .headedCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "First steps"))
    }

    private func row(_ step: FirstStep) -> some View {
        HStack(spacing: 10) {
            Image(systemName: step.isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(step.isDone ? Ink.positive : Ink.text3)
                .accessibilityLabel(step.isDone ? String(localized: "Done") : String(localized: "To do"))
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(step.kind))
                    .font(Face.ui(13, .medium))
                    .foregroundStyle(step.isDone ? Ink.text3 : Ink.text)
                Text(Self.detail(step.kind))
                    .font(Face.row)
                    .foregroundStyle(Ink.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            if !step.isDone { button(step.kind) }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func button(_ kind: FirstStep.Kind) -> some View {
        switch kind {
        case .addRow:
            Button {
                commands.send(.focusQuickAdd)
            } label: {
                HStack(spacing: 6) {
                    Text(String(localized: "Add a row"))
                    // The menu item says the shortcut to VoiceOver already.
                    KeyCap(text: "\u{2318}K")
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.chrome())
        case .importStatement:
            Button(String(localized: "Import Statement\u{2026}")) {
                commands.send(.importStatement)
            }
            .buttonStyle(.chrome())
        case .createFlows:
            Button(String(localized: "Open Setup")) { store.tab = .setup }
                .buttonStyle(.chrome())
        case .connectServer:
            Button(String(localized: "Connect a Server\u{2026}")) {
                SettingsNavigation.shared.pane = .account
                openSettings()
            }
            .buttonStyle(.chrome())
        }
    }

    private static func title(_ kind: FirstStep.Kind) -> String {
        switch kind {
        case .addRow: String(localized: "Record the first expense")
        case .importStatement: String(localized: "Import a statement")
        case .createFlows: String(localized: "Create your flows")
        case .connectServer: String(localized: "Connect a server")
        }
    }

    private static func detail(_ kind: FirstStep.Kind) -> String {
        switch kind {
        case .addRow: String(localized: "On one line from anywhere with ⌘K, or in the empty line of the Ledger.")
        case .importStatement: String(localized: "The CSV your bank or card exports; you can also drop the file on the window.")
        case .createFlows: String(localized: "What the money is meant for: groceries, holidays, emergencies.")
        case .connectServer: String(localized: "To have the vault on your other Macs, or to share it. Without one it stays on this Mac.")
        }
    }
}
