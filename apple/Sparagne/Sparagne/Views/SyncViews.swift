import SwiftUI
import SparagneCore

/// What the server refused, kept by the core until it is dismissed.
struct RejectedChangesSheet: View {
    let engine: SyncEngine
    @Environment(\.dismiss) private var dismiss
    /// The last dismissal left something in the list.
    @State private var dismissalFailed = false

    var body: some View {
        FormSheet(
            String(localized: "Refused changes"),
            subtitle: String(localized: "The server did not accept these changes, so they are not in your balances."),
            width: 480
        ) {
            if engine.rejected.isEmpty {
                Panel {
                    VStack(spacing: 6) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(Ink.text3)
                            .accessibilityHidden(true)
                        Text(String(localized: "Nothing was refused"))
                            .font(Face.ui(12.5))
                            .foregroundStyle(Ink.text2)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 116)
                }
            } else {
                Panel(padding: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(engine.rejected.enumerated()), id: \.element.id) { index, change in
                                if index > 0 { Hairline() }
                                RejectedRow(change: change) {
                                    Task { dismissalFailed = await !engine.dismiss(change) }
                                }
                            }
                        }
                    }
                    .frame(height: 220)
                }
            }
            if dismissalFailed {
                FormNote(
                    String(localized: "The change could not be removed from the list. Try again."),
                    tone: .negative, indented: false
                )
            }
        } footer: {
            Button(String(localized: "Dismiss All")) {
                Task { dismissalFailed = await !engine.dismissAllRejected() }
            }
                .buttonStyle(.chrome(.bordered))
                .disabled(engine.rejected.isEmpty)
            FormPrimaryButton(title: String(localized: "Close"), role: .cancel) { dismiss() }
        }
    }
}

/// One refused change: what it was, the server's reason, and where.
private struct RejectedRow: View {
    let change: RejectedEntry
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(change.summary)
                    .font(Face.ui(13))
                    .foregroundStyle(Ink.text)
                Text(change.reason)
                    .font(Face.ui(11.5))
                    .foregroundStyle(Ink.text2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "\(change.vaultName) · \(change.kindName)")
                    .font(Face.footnote)
                    .foregroundStyle(Ink.text3)
            }
            Spacer(minLength: 8)
            Button(String(localized: "Dismiss"), action: dismiss)
                .buttonStyle(.chrome(.ghost, small: true))
                .explained(String(localized: "Takes it off this list; nothing else changes, as it is not in the balances already"))
        }
        .padding(.horizontal, Metrics.cardPad)
        .padding(.vertical, 8)
    }
}

/// Who else can see and write a vault. Owner only: the button that opens it
/// is hidden otherwise.
struct ShareVaultSheet: View {
    let engine: SyncEngine
    let vault: VaultView

    @Environment(\.dismiss) private var dismiss
    @State private var members: [MemberEntry] = []
    @State private var newUsername = ""
    @State private var newRole: MemberRole = .editor
    @State private var message: String?
    @State private var busy = false

    private var trimmedUsername: String {
        newUsername.trimmed
    }

    var body: some View {
        FormSheet(String(localized: "Share Vault"), subtitle: vault.name, width: 460) {
            FormNote(
                String(localized: "Whoever you add needs an account on the same server as you. An editor adds and changes everything as you do; a viewer only reads. Only you can share the vault or remove someone."),
                indented: false
            )
            FormGroup(String(localized: "Members")) {
                Panel(padding: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                                if index > 0 { Hairline() }
                                memberRow(member)
                            }
                        }
                    }
                    .frame(height: 160)
                }
            }

            HStack(spacing: 8) {
                // No label column here: the field says what it is in its
                // empty state.
                FormTextField(label: String(localized: "Username"), text: $newUsername, prompt: String(localized: "Username"))
                FormPicker(
                    label: String(localized: "Role"),
                    selection: $newRole,
                    options: [MemberRole.editor, .viewer],
                    title: \.label
                )
                .frame(width: Metrics.scaled(120))
                .explained(String(localized: "An editor may change the vault, a viewer only reads it"))
                Button(String(localized: "Add")) {
                    let username = trimmedUsername
                    act {
                        try await engine.setMember(vaultId: vault.id, username: username, role: newRole)
                        newUsername = ""
                    }
                }
                .buttonStyle(.chrome(.bordered))
                .disabled(trimmedUsername.isEmpty || busy)
                .explained(String(localized: "Shares the vault with them; adding someone already here changes their role"))
            }

            if let message {
                FormNote(message, tone: .negative, indented: false)
            }

            InviteLinksSection(engine: engine, vault: vault) { await load() }
        } footer: {
            FormPrimaryButton(title: String(localized: "Done"), role: .cancel) { dismiss() }
        }
        .task { await load() }
    }

    private func memberRow(_ member: MemberEntry) -> some View {
        HStack(spacing: 8) {
            Text(member.username)
                .foregroundStyle(Ink.text)
            Spacer(minLength: 8)
            Text(member.role.label)
                .foregroundStyle(Ink.text2)
            if member.role != .owner {
                FormDestructiveButton(title: String(localized: "Remove"), small: true) {
                    act { try await engine.removeMember(vaultId: vault.id, username: member.username) }
                }
                .explained(String(localized: "Stops sharing the vault with them; what they wrote stays"))
            }
        }
        .font(Face.ui(13))
        .padding(.horizontal, Metrics.cardPad)
        .frame(minHeight: 32)
    }

    private func load() async {
        do {
            members = try await engine.members(ofVault: vault.id)
            message = nil
        } catch {
            message = ErrorMessages.text(for: error)
        }
    }

    /// Runs a member change, then reloads the list from the server so the
    /// sheet never guesses what the server did. What went wrong is written
    /// last: a list that loads clears the message.
    private func act(_ work: @MainActor @escaping () async throws -> Void) {
        busy = true
        Task {
            var failure: String?
            do {
                try await work()
            } catch {
                failure = ErrorMessages.text(for: error)
            }
            await load()
            if let failure { message = failure }
            busy = false
        }
    }
}

/// The Settings window's account pane: which server, who I am, and where the sync stands.
/// Drawn with the form kit at a sheet's density, so the window reads as one
/// more panel of the app rather than the system's grouped form.
struct AccountSettingsView: View {
    let engine: SyncEngine

    @State private var busy = false
    @State private var changingPassword = false
    @State private var usingInvite = false

    var body: some View {
        @Bindable var account = engine.account
        VStack(alignment: .leading, spacing: 20) {
            ServerAddressForm(engine: engine)

            if let name = account.username {
                FormGroup(String(localized: "Account")) {
                    FormValueRow(String(localized: "Signed in as"), value: name)
                    if let expiry = account.expiresAt {
                        FormNote(String(localized: "Signed in until \(expiry.formatted(date: .long, time: .shortened))"))
                    }
                    if let failure = account.tokenSaveFailure {
                        // Not an error: this session works, the next launch
                        // will ask for the password again.
                        FormNote(
                            String(localized: "Your login could not be saved in the Keychain; you'll need to log in again next time."),
                            tone: .warning,
                            detail: failure
                        )
                    }
                    FormRow("") {
                        HStack(spacing: 8) {
                            Button(String(localized: "Change Password…")) { changingPassword = true }
                                .explained(String(localized: "Choose a new password for this account"))
                            Button(String(localized: "Log Out")) {
                                busy = true
                                Task {
                                    await engine.logOut()
                                    busy = false
                                }
                            }
                            .explained(String(localized: "Stop syncing on this Mac"))
                        }
                        .buttonStyle(.chrome(.bordered))
                        .disabled(busy)
                    }
                }
            } else {
                FormGroup(String(localized: "Person")) {
                    FormRow(String(localized: "Name in the ledger")) {
                        FormTextField(
                            label: String(localized: "Name in the ledger"),
                            text: $account.localAuthor,
                            prompt: AccountStore.systemAuthor
                        )
                    }
                    .onChange(of: account.localAuthor) { _, _ in
                        Task { await engine.adoptLocalAuthor() }
                    }
                    FormNote(String(localized: "Signs the rows you add while logged out; an account's name takes over when you log in."))
                }

                AccountLoginForm(engine: engine)
            }

            FormGroup(String(localized: "Invite")) {
                FormRow("") {
                    Button(String(localized: "I Have an Invite\u{2026}")) { usingInvite = true }
                        .buttonStyle(.chrome(.bordered))
                        .explained(String(localized: "Join a vault with a link someone sent you"))
                }
            }

            FormGroup(String(localized: "Status")) {
                FormValueRow(String(localized: "Sync"), value: statusText)
                if let pending = engine.pendingCount, pending > 0 {
                    FormValueRow(
                        String(localized: "Waiting to sync"),
                        value: pending.formatted(.number)
                    )
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .sheet(isPresented: $changingPassword) { ChangePasswordSheet(engine: engine) }
        .sheet(isPresented: $usingInvite) { UseInviteSheet(engine: engine) }
    }

    /// The top bar's pill says the same, in the same words.
    private var statusText: String {
        SyncPillState(engine: engine).settingsText
    }
}
