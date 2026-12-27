import SwiftUI

/// The server's address and a way to try it, in Settings and on the first run's account page.
struct ServerAddressForm: View {
    let engine: SyncEngine

    @State private var test: ConnectionTest = .idle

    enum ConnectionTest: Equatable {
        case idle
        case running
        case reached
        case failed(String, detail: String?)
    }

    var body: some View {
        @Bindable var account = engine.account
        FormGroup(String(localized: "Server")) {
            FormRow(
                String(localized: "Server address"),
                help: String(localized: "Where your Sparagne server answers; log out to change it")
            ) {
                FormTextField(
                    label: String(localized: "Server address"),
                    text: $account.serverURLText,
                    prompt: "https://\u{2026}"
                )
                .textContentType(.URL)
            }
            .disabled(engine.isLoggedIn)
            if !account.hasServerAddress {
                FormNote(String(localized: "The Sparagne server that keeps your Macs in step. Without one, everything stays on this Mac."))
            }
            if account.hasServerAddress, account.baseURL == nil {
                FormNote(String(localized: "The address starts with https://, such as https://sparagne.example.com."))
            }
            FormRow("") {
                HStack(spacing: 8) {
                    Button(String(localized: "Test Connection")) { runTest() }
                        .buttonStyle(.chrome(.bordered))
                        .disabled(account.baseURL == nil || test == .running)
                        .explained(String(localized: "Ask the server whether it is there, without logging in"))
                    if test == .running { ProgressView().controlSize(.small) }
                }
            }
            switch test {
            case .idle, .running:
                EmptyView()
            case .reached:
                FormNote(String(localized: "The server answers."))
            case .failed(let headline, let detail):
                FormNote(headline, tone: .negative, detail: detail)
            }
        }
        // The answer was about the address as it was.
        .onChange(of: account.serverURLText) { _, _ in test = .idle }
    }

    private func runTest() {
        let address = engine.account.serverURLText
        test = .running
        Task {
            let result = await outcome()
            // Edited while the request was out: the answer is another
            // address's.
            if engine.account.serverURLText == address { test = result }
        }
    }

    private func outcome() async -> ConnectionTest {
        do {
            try await engine.testConnection()
            return .reached
        } catch {
            return .failed(ErrorMessages.headline(for: error), detail: ErrorMessages.detail(for: error))
        }
    }
}

/// Logging in, or making a new account: the same two fields, and for a new
/// account the password typed twice, since nobody but the server's keeper
/// can give another one. With an `invite` whoever logs in joins its vault too,
/// on its server; that starts from a new account, where the invite may make
/// one.
struct AccountLoginForm: View {
    let engine: SyncEngine
    var invite: InviteRedemption? = nil

    @State private var username = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var registering = false
    @State private var busy = false

    var body: some View {
        FormGroup(String(localized: "Account")) {
            FormRow(String(localized: "Username")) {
                FormTextField(label: String(localized: "Username"), text: $username)
            }
            if registering, let hint = usernameHint { FormNote(hint) }
            FormRow(String(localized: "Password")) {
                FormTextField(label: String(localized: "Password"), text: $password, secure: true)
            }
            if registering {
                if let hint = passwordHint { FormNote(hint) }
                FormRow(String(localized: "Confirm password")) {
                    FormTextField(label: String(localized: "Confirm password"), text: $confirmation, secure: true)
                }
                if let hint = confirmationHint { FormNote(hint) }
            }
            FormRow("") {
                HStack(spacing: 8) {
                    if registering {
                        Button(String(localized: "Register")) { authenticate() }
                            .buttonStyle(.chrome(.primary))
                            .keyboardShortcut(.defaultAction)
                            .disabled(!canRegister)
                            .explained(String(localized: "Make the account on the server and log in"))
                        Button(invite == nil ? String(localized: "Cancel") : String(localized: "I Have an Account")) {
                            setRegistering(false)
                        }
                        .buttonStyle(.chrome(.ghost))
                    } else {
                        Button(String(localized: "Log In")) { authenticate() }
                            .buttonStyle(.chrome(.primary))
                            .keyboardShortcut(.defaultAction)
                            .disabled(!canLogIn)
                            .explained(String(localized: "Sync this Mac's vaults with the account's"))
                        if mayRegister {
                            Button(String(localized: "New Account\u{2026}")) { setRegistering(true) }
                                .buttonStyle(.chrome(.bordered))
                                .explained(String(localized: "Make a new account on this server"))
                        }
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(busy)
            }
            if let failure = invite?.failure {
                FormNote(failure.headline, tone: .negative, detail: failure.detail)
            } else if invite == nil, let message = engine.authMessage {
                // The server's own English, as the detail.
                FormNote(message, tone: .negative, detail: engine.authDetail)
            }
            if !mayRegister {
                FormNote(String(localized: "This server does not make accounts from an invite: ask whoever runs it for one, then log in with it here."))
            }
            FormNote(
                registering
                    ? String(localized: "Keep the password somewhere safe: it cannot be recovered from here.")
                    : String(localized: "Forgot the password? Whoever runs the server can set a new one, with: sparagne-server user passwd <name>")
            )
        }
        .onAppear {
            // A new account is not the one that logged in here last.
            registering = invite != nil && mayRegister
            username = registering ? "" : engine.account.lastUsername
        }
    }

    /// The name as the server will read it: trimmed and lowercased.
    private var normalizedUsername: String { AccountRules.normalize(username: username) }

    /// Whether to offer a new account: always without an invite, since only
    /// the server's answer to one says whether it takes any.
    private var mayRegister: Bool { invite?.preview?.mayRegister ?? true }

    /// An invite brings its own.
    private var hasServer: Bool { invite != nil || engine.account.hasServerAddress }

    private var canLogIn: Bool {
        hasServer && !normalizedUsername.isEmpty && !password.isEmpty
    }

    /// Register holds the server's rules up front; logging in only needs
    /// something in every field, as an existing account logs in whatever the
    /// form thinks of its name.
    private var canRegister: Bool {
        hasServer
            && AccountRules.isValidUsername(normalizedUsername)
            && AccountRules.isValidPassword(password)
            && confirmation == password
    }

    private var usernameHint: String? {
        guard !normalizedUsername.isEmpty, !AccountRules.isValidUsername(normalizedUsername) else { return nil }
        return String(localized: "New accounts need 3 to 32 characters: a–z, 0–9, “_”, “.” or “-”.")
    }

    private var passwordHint: String? {
        guard !password.isEmpty, !AccountRules.isValidPassword(password) else { return nil }
        return String(localized: "New accounts need a password of at least 8 characters.")
    }

    private var confirmationHint: String? {
        guard !confirmation.isEmpty, confirmation != password else { return nil }
        return String(localized: "The two passwords do not match.")
    }

    private func setRegistering(_ on: Bool) {
        registering = on
        confirmation = ""
    }

    private func authenticate() {
        let name = normalizedUsername
        let secret = password
        busy = true
        Task {
            if let invite {
                await invite.join(username: name, password: secret, registering: registering)
            } else if registering {
                await engine.register(username: name, password: secret)
            } else {
                await engine.logIn(username: name, password: secret)
            }
            if engine.isLoggedIn {
                password = ""
                setRegistering(false)
            }
            busy = false
        }
    }
}
