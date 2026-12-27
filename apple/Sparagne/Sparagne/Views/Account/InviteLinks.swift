import AppKit
import SwiftUI
import SparagneCore

/// The Share sheet's links: one works for somebody with no account yet, and
/// without knowing their username.
struct InviteLinksSection: View {
    /// Whoever used a link is a member by now.
    let reloadMembers: @MainActor () async -> Void

    @State private var invites: VaultInvites
    @State private var role: MemberRole = .editor
    @State private var copied = false

    init(engine: SyncEngine, vault: VaultView, reloadMembers: @escaping @MainActor () async -> Void) {
        self.reloadMembers = reloadMembers
        _invites = State(initialValue: VaultInvites(engine: engine, vaultId: vault.id))
    }

    var body: some View {
        FormGroup(String(localized: "Invites")) {
            if invites.isUnsupported {
                FormNote(
                    String(localized: "This server does not support invites yet"),
                    detail: ErrorMessages.recovery(for: "invites_unsupported"),
                    indented: false
                )
            } else {
                FormNote(
                    String(localized: "Or send a link: it needs no username, works once, and whoever pastes it in Sparagne can make their account with it. Anyone who has the link can use it."),
                    indented: false
                )
                HStack(spacing: 8) {
                    FormPicker(
                        label: String(localized: "Role"),
                        selection: $role,
                        options: [MemberRole.editor, .viewer],
                        title: \.label
                    )
                    .frame(width: Metrics.scaled(120))
                    .explained(String(localized: "An editor may change the vault, a viewer only reads it"))
                    Button(String(localized: "Create Invite Link")) {
                        copied = false
                        run { await invites.create(role: role) }
                    }
                    .buttonStyle(.chrome(.bordered))
                    .explained(String(localized: "Make a link that lets one person into this vault"))
                    if invites.busy { ProgressView().controlSize(.small) }
                }
                .disabled(invites.busy)
                if let fresh = invites.fresh { freshLink(fresh) }
                if !invites.entries.isEmpty { list }
            }
            if let failure = invites.failure {
                FormNote(failure, tone: .negative, indented: false)
            }
        }
        .task { await invites.load() }
    }

    @ViewBuilder
    private func freshLink(_ fresh: VaultInvites.Fresh) -> some View {
        HStack(spacing: 8) {
            FormBox {
                Text(verbatim: fresh.link)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityLabel(String(localized: "Invite link"))
                    .accessibilityValue(fresh.link)
            }
            Button(copied ? String(localized: "Copied") : String(localized: "Copy Link")) {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(fresh.link, forType: .string)
            }
            .buttonStyle(.chrome(.primary))
            .explained(String(localized: "Copy the link, to send it in a message"))
        }
        FormNote(
            String(localized: "Copy it now: it is not shown again. It works until \(fresh.expiresAt.formatted(date: .long, time: .shortened))."),
            indented: false
        )
    }

    private var list: some View {
        Panel(padding: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(invites.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Hairline() }
                        row(entry)
                    }
                }
            }
            .frame(height: 96)
        }
    }

    private func row(_ entry: InviteEntry) -> some View {
        HStack(spacing: 8) {
            Text(entry.stateText)
                .foregroundStyle(entry.state == .pending ? Ink.text : Ink.text2)
            Spacer(minLength: 8)
            Text(entry.role.label)
                .foregroundStyle(Ink.text2)
            // A used one is a member, removed in the list above.
            if entry.state != .used {
                FormDestructiveButton(
                    title: entry.state == .pending ? String(localized: "Cancel Invite") : String(localized: "Remove"),
                    small: true
                ) {
                    run { await invites.revoke(entry) }
                }
                .disabled(invites.busy)
                .explained(String(localized: "The link stops working"))
            }
        }
        .font(Face.ui(13))
        .padding(.horizontal, Metrics.cardPad)
        .frame(minHeight: 32)
    }

    private func run(_ work: @MainActor @escaping () async -> Void) {
        Task {
            await work()
            await reloadMembers()
        }
    }
}
