import Foundation
import Observation

/// Using an invite: paste the link, see what it is to, then join it with the
/// account logged in or with one made or logged in on the spot.
@Observable
final class InviteRedemption {
    enum Step: Equatable {
        /// No link looked at yet.
        case paste
        /// The account logged in is on the invite's server: one click.
        case join
        /// Nobody is logged in: an account comes first.
        case signIn
        /// Logged in on another server, at this host: one at a time.
        case otherServer(String)
        /// In the vault of this name.
        case joined(String)
    }

    struct Failure: Equatable {
        let headline: String
        let detail: String?
    }

    @ObservationIgnored private let engine: SyncEngine

    /// What was pasted, the link and anything around it. Another one starts
    /// over.
    var pasted = "" {
        didSet {
            guard pasted != oldValue else { return }
            step = .paste
            preview = nil
            failure = nil
        }
    }

    /// Set when an answer arrives, not read from the engine: a session that
    /// opens half way through joining would otherwise change the form.
    private(set) var step: Step = .paste
    private(set) var preview: InvitePreview?
    private(set) var failure: Failure?
    private(set) var busy = false

    init(engine: SyncEngine) {
        self.engine = engine
    }

    var link: InviteLink? { InviteLink(pasted: pasted) }

    /// Something is there, and no invite in it.
    var isNoInvite: Bool { !pasted.isBlank && link == nil }

    /// The server this Mac synced with until now, when joining leaves it for
    /// another: its vaults are not on the new one.
    var serverLeft: String? {
        guard step == .signIn, !engine.account.lastUsername.isEmpty,
              let link, let current = engine.account.baseURL, !link.isOn(current)
        else { return nil }
        return InviteLink.host(of: current)
    }

    /// Asks the invite's server what it is to.
    func look() async {
        guard let link else { return }
        await attempt { [self] in
            let answer = try await engine.preview(link)
            // Edited while the request was out: the answer is another
            // invite's.
            guard self.link == link else { return }
            preview = answer
            step = nextStep(for: link)
        }
    }

    func accept() async {
        guard let link, let preview, step == .join else { return }
        await attempt { [self] in
            try await engine.accept(link)
            step = .joined(preview.vaultName)
        }
    }

    func join(username: String, password: String, registering: Bool) async {
        guard let link, let preview, step == .signIn else { return }
        await attempt(loggingIn: !registering) { [self] in
            try await engine.join(link, username: username, password: password, registering: registering)
            step = .joined(preview.vaultName)
        }
    }

    private func nextStep(for link: InviteLink) -> Step {
        guard engine.isLoggedIn, let current = engine.account.baseURL else { return .signIn }
        return link.isOn(current) ? .join : .otherServer(InviteLink.host(of: current))
    }

    private func attempt(loggingIn: Bool = false, _ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        failure = nil
        do {
            try await work()
        } catch let error as ServerError where loggingIn && error.isUnauthorized {
            // On the login route a 401 is the credentials, not a session.
            failure = Failure(headline: ErrorMessages.wrongCredentials, detail: nil)
        } catch {
            failure = Failure(headline: ErrorMessages.headline(for: error), detail: ErrorMessages.detail(for: error))
        }
        busy = false
    }
}
