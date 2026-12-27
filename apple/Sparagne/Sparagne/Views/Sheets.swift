import SwiftUI
import SparagneCore

/// First run, and "New Vault…": a vault plus its first wallet, or on the first run the account whose vaults to fetch.
struct OnboardingSheet: View {
    let isFirstRun: Bool
    /// The names of the other vaults the new one's owner already has
    /// (`VaultNaming.siblingNames`), for the duplicate-name warning. Before
    /// `create`, so a caller can pass it and keep `create` as the trailing
    /// closure.
    var takenNames: [String] = []
    /// The account the first run can start from instead of a new vault; `nil`
    /// in a demo database.
    var engine: SyncEngine? = nil
    let create: (_ vaultName: String, _ walletName: String, _ openingBalance: Int64) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Named in the app's language, as the default categories are.
    @State private var vaultName = String(localized: "Main")
    @State private var walletName = String(localized: "Cash")
    @State private var openingBalance = ""
    @State private var page: Page = .vault
    /// Made when its page opens.
    @State private var invite: InviteRedemption?

    enum Page {
        case vault
        /// The login, then the wait for the account's vaults.
        case account
        /// A link to somebody's vault, with or without an account.
        case invite
    }

    /// Zero when blank, `nil` while the text is not an amount.
    private var openingMinor: Int64? {
        do {
            return try LedgerMoney.cell(openingBalance, currency: .eur) ?? 0
        } catch {
            return nil
        }
    }

    private var canCreate: Bool {
        !vaultName.trimmingCharacters(in: .whitespaces).isEmpty
            && !walletName.trimmingCharacters(in: .whitespaces).isEmpty
            && openingMinor != nil
    }

    var body: some View {
        FormSheet(title, subtitle: subtitle) {
            if let engine, page == .account {
                accountPage(engine)
            } else if let engine, page == .invite, let invite {
                InviteForm(engine: engine, invite: invite)
                    // The vault closes the sheet as it arrives; until then,
                    // or if it does not, the account's page says why.
                    .onChange(of: invite.step) { _, step in
                        if case .joined = step { page = .account }
                    }
            } else {
                vaultFields
            }
        } footer: {
            if let engine, page == .account {
                accountButtons(engine)
            } else if page == .invite {
                FormCancelButton(title: String(localized: "Back")) { page = .vault }
            } else {
                vaultButtons
            }
        }
    }

    private var title: String {
        if page == .account { return String(localized: "Log In to Your Account") }
        if page == .invite { return String(localized: "Use an Invite") }
        return isFirstRun ? String(localized: "Welcome to Sparagne") : String(localized: "New Vault")
    }

    private var subtitle: String? {
        if page == .account {
            return String(localized: "Your vaults arrive from the server as soon as you log in.")
        }
        if page == .invite {
            return String(localized: "Someone sent you a link to their vault. Paste it here.")
        }
        // The three concepts, once, before the first one is named.
        return isFirstRun
            ? String(localized: "A vault holds your wallets, flows and transactions. A wallet is where the money sits; a flow is what it is meant for.")
            : nil
    }

    // MARK: - A new vault

    @ViewBuilder
    private var vaultFields: some View {
        FormGroup {
            FormRow(String(localized: "Vault name")) {
                FormTextField(label: String(localized: "Vault name"), text: $vaultName)
            }
            if let taken = VaultNaming.duplicate(of: vaultName, in: takenNames) {
                DuplicateNameWarning(name: taken)
            }
            FormRow(
                String(localized: "First wallet"),
                help: String(localized: "Where your money sits, such as an account, a card or cash; more are added in Setup")
            ) {
                FormTextField(label: String(localized: "First wallet"), text: $walletName)
            }
            FormRow(
                String(localized: "Opening balance"),
                help: String(localized: "What is in it today, such as 1.250,00; with a minus for a card in debt, empty for zero")
            ) {
                FormTextField(label: String(localized: "Opening balance"), text: $openingBalance, prompt: MoneyPrompt.zero)
            }
            // The core's `Currency` has the euro alone, and a vault's cannot be changed.
            FormNote(String(localized: "Amounts are in euro; other currencies are not supported yet."))
        }
        if offersAccount {
            FormNote(
                String(localized: "Already using Sparagne on another Mac, or invited to someone's vault? Log in instead: there is no vault to create."),
                indented: false
            )
        }
    }

    @ViewBuilder
    private var vaultButtons: some View {
        if offersAccount {
            Button(String(localized: "I Already Have an Account\u{2026}")) { page = .account }
                .buttonStyle(.chrome(.bordered))
            if let engine {
                Button(String(localized: "I Have an Invite\u{2026}")) {
                    invite = InviteRedemption(engine: engine)
                    page = .invite
                }
                .buttonStyle(.chrome(.bordered))
            }
        }
        if !isFirstRun {
            FormCancelButton { dismiss() }
        }
        FormPrimaryButton(title: String(localized: "Create")) {
            create(
                vaultName.trimmingCharacters(in: .whitespaces),
                walletName.trimmingCharacters(in: .whitespaces),
                openingMinor ?? 0
            )
            dismiss()
        }
        .disabled(!canCreate)
    }

    /// Not for one more vault, and not in a demo database, which never syncs.
    private var offersAccount: Bool { isFirstRun && engine != nil }

    // MARK: - An account's vaults

    /// The Settings window's own forms; the login syncs, and the sync joins
    /// every vault of the account. The window closes the sheet as the first
    /// one arrives (`MainWindow`).
    @ViewBuilder
    private func accountPage(_ engine: SyncEngine) -> some View {
        if let name = engine.account.username {
            FormGroup(String(localized: "Account")) {
                FormValueRow(String(localized: "Signed in as"), value: name)
                switch pickup(engine) {
                case .fetching:
                    FormRow("") {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(String(localized: "Fetching your vaults\u{2026}"))
                                .font(Face.ui(12))
                                .foregroundStyle(Ink.text2)
                        }
                    }
                case .noVaults:
                    FormNote(String(localized: "This account has no vaults yet. Create the first one, or wait here: one shared with you opens by itself."))
                case .failed(let message):
                    FormNote(message, tone: .negative)
                }
            }
        } else {
            ServerAddressForm(engine: engine)
            AccountLoginForm(engine: engine)
        }
    }

    @ViewBuilder
    private func accountButtons(_ engine: SyncEngine) -> some View {
        FormCancelButton(title: String(localized: "Back")) { page = .vault }
        if engine.isLoggedIn {
            switch pickup(engine) {
            case .fetching:
                EmptyView()
            case .noVaults:
                FormPrimaryButton(title: String(localized: "Create a Vault")) { page = .vault }
            case .failed:
                FormPrimaryButton(title: String(localized: "Try Again")) {
                    Task { await engine.syncNow() }
                }
            }
        }
    }

    private func pickup(_ engine: SyncEngine) -> VaultPickup {
        VaultPickup.resolve(status: engine.status, lastSyncAt: engine.lastSyncAt)
    }
}

/// A single text field with Cancel and Save: Rename Vault.
struct RenameSheet: View {
    let title: String
    let name: String
    /// Names the new one would be confused with, for a warning that never
    /// blocks: the owner's other vaults when a vault is renamed
    /// (`VaultNaming.siblingNames`), nothing otherwise.
    let takenNames: [String]
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(title: String, name: String, takenNames: [String] = [], save: @escaping (String) -> Void) {
        self.title = title
        self.name = name
        self.takenNames = takenNames
        self.save = save
        _text = State(initialValue: name)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespaces) }
    private var canSave: Bool { !trimmed.isEmpty && trimmed != name }

    var body: some View {
        FormSheet(title, subtitle: name, width: 420) {
            FormGroup {
                FormRow(String(localized: "Name")) {
                    FormTextField(label: String(localized: "Name"), text: $text)
                }
                if trimmed != name, let taken = VaultNaming.duplicate(of: trimmed, in: takenNames) {
                    DuplicateNameWarning(name: taken)
                }
            }
        } footer: {
            FormCancelButton { dismiss() }
            FormPrimaryButton(title: String(localized: "Save")) {
                save(trimmed)
                dismiss()
            }
            .disabled(!canSave)
        }
    }
}

/// The confirmation before `DeleteVault`, worded once for the Vault menu,
/// the palette and the management sheet.
struct DeleteVaultSheet: View {
    let vault: VaultView
    let delete: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FormSheet(String(localized: "Delete Vault")) {
            ConfirmationText(
                question: String(localized: "Delete \u{201C}\(vault.name)\u{201D}?"),
                consequences: String(localized: "Its wallets, flows, transactions and recurring templates go with it. It disappears from every device of every member as they sync; the server keeps its history only to bring the deletion to them. This cannot be undone.")
            )
        } footer: {
            FormCancelButton { dismiss() }
            // Destructive, so ↩ does not trigger it.
            FormDestructiveButton(title: String(localized: "Delete")) {
                delete()
                dismiss()
            }
        }
    }
}

// MARK: - Vault names

/// Vault names are labels: two vaults may share one, even with the same
/// owner, so the sheets warn and the lists tell the two apart.
enum VaultNaming {
    /// The name as a list shows it, with the owner appended when another
    /// listed vault has the same name.
    static func label(for vault: VaultView, among vaults: [VaultView]) -> String {
        let clashes = vaults.contains { other in
            other.id != vault.id && same(other.name, vault.name)
        }
        return clashes ? "\(vault.name) (\(vault.owner))" : vault.name
    }

    /// The names of `owner`'s vaults, but `excluding`'s own: what a new or
    /// renamed vault of theirs would be confused with.
    static func siblingNames(owner: String, excluding vaultId: Uuid? = nil, in vaults: [VaultView]) -> [String] {
        vaults.filter { $0.owner == owner && $0.id != vaultId }.map(\.name)
    }

    /// The name among `names` that `name` repeats, ignoring case and the
    /// spaces the sheets trim anyway.
    static func duplicate(of name: String, in names: [String]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return names.first { same($0, trimmed) }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespaces))
            == .orderedSame
    }
}

/// The non-blocking note under a vault name another vault already has.
private struct DuplicateNameWarning: View {
    let name: String

    var body: some View {
        FormNote(
            String(localized: "Another vault of the same owner is already called \u{201C}\(name)\u{201D}. The name is allowed, but the two will be hard to tell apart."),
            tone: .warning
        )
    }
}

/// The body of a sheet that confirms what it cannot take back: the question, then what goes with it.
struct ConfirmationText: View {
    let question: String
    let consequences: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question)
                .font(Face.ui(13, .medium))
                .foregroundStyle(Ink.text)
            Text(consequences)
                .font(Face.ui(12.5))
                .foregroundStyle(Ink.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The grey `0,00` of an empty amount field, as the inspector's amount
/// shows it: the format the field reads.
enum MoneyPrompt {
    static let zero = "0,00"
}
