import SwiftUI

/// Using an invite, in Settings and on the first run: the link, what it is
/// to, and the account to join with (`InviteRedemption`).
struct InviteForm: View {
    let engine: SyncEngine
    @Bindable var invite: InviteRedemption

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormGroup(String(localized: "Invite")) {
                FormRow(String(localized: "Link")) {
                    FormTextField(
                        label: String(localized: "Link"),
                        text: $invite.pasted,
                        prompt: String(localized: "Paste it here")
                    )
                }
                .disabled(invite.busy || isDone)
                if invite.isNoInvite {
                    FormNote(String(localized: "There is no invite in this: it is a link like https://sparagne.example.com/invite#\u{2026}"))
                }
                if invite.step == .paste {
                    FormRow("") {
                        HStack(spacing: 8) {
                            Button(String(localized: "Continue")) { Task { await invite.look() } }
                                .buttonStyle(.chrome(.primary))
                                .keyboardShortcut(.defaultAction)
                                .disabled(invite.link == nil || invite.busy)
                                .explained(String(localized: "Ask the server what the invite is to; nothing is joined yet"))
                            if invite.busy { ProgressView().controlSize(.small) }
                        }
                    }
                    failureNote
                }
                if let preview = invite.preview { facts(preview) }
            }
            switch invite.step {
            case .paste, .joined:
                EmptyView()
            case .join:
                FormGroup {
                    FormRow("") {
                        HStack(spacing: 8) {
                            Button(String(localized: "Join Vault")) { Task { await invite.accept() } }
                                .buttonStyle(.chrome(.primary))
                                .keyboardShortcut(.defaultAction)
                                .disabled(invite.busy)
                                .explained(String(localized: "The vault appears among yours"))
                            if invite.busy { ProgressView().controlSize(.small) }
                        }
                    }
                    failureNote
                }
            case .otherServer(let host):
                FormNote(
                    String(localized: "This Mac is logged in to another server, \(host). Log out in Account & Server first, then use the invite."),
                    tone: .warning
                )
            case .signIn:
                if let left = invite.serverLeft {
                    FormNote(
                        String(localized: "This Mac synced with \(left) until now. Its shared vaults stop syncing here once you join on another server."),
                        tone: .warning
                    )
                }
                AccountLoginForm(engine: engine, invite: invite)
            }
        }
    }

    private var isDone: Bool {
        if case .joined = invite.step { true } else { false }
    }

    @ViewBuilder
    private var failureNote: some View {
        if let failure = invite.failure {
            FormNote(failure.headline, tone: .negative, detail: failure.detail)
        }
    }

    @ViewBuilder
    private func facts(_ preview: InvitePreview) -> some View {
        FormValueRow(String(localized: "Vault"), value: preview.vaultName)
        FormValueRow(String(localized: "Invited by"), value: preview.invitedBy)
        FormValueRow(String(localized: "Role"), value: preview.role.label)
        // Before a password is typed: whose server gets it.
        FormValueRow(String(localized: "Server"), value: invite.link?.host ?? "")
        if case .joined(let name) = invite.step {
            FormNote(String(localized: "You are in: \u{201C}\(name)\u{201D} is among your vaults."))
        }
    }
}

/// The form on its own, opened from Settings.
struct UseInviteSheet: View {
    let engine: SyncEngine

    @Environment(\.dismiss) private var dismiss
    @State private var invite: InviteRedemption

    init(engine: SyncEngine) {
        self.engine = engine
        _invite = State(initialValue: InviteRedemption(engine: engine))
    }

    var body: some View {
        FormSheet(
            String(localized: "Use an Invite"),
            subtitle: String(localized: "Someone sent you a link to their vault. Paste it here.")
        ) {
            InviteForm(engine: engine, invite: invite)
        } footer: {
            if case .joined = invite.step {
                FormPrimaryButton(title: String(localized: "Done")) { dismiss() }
            } else {
                FormCancelButton { dismiss() }
            }
        }
    }
}
