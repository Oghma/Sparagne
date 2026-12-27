import Foundation
import SparagneCore
import Testing

@testable import Sparagne

struct InviteLinkTests {
    @Test("A link is found in the message it was sent in, and spelled back the same")
    func parsing() throws {
        let link = try #require(InviteLink(pasted: "https://casa.example.com/invite#aB3-_x"))
        #expect(link.server == "https://casa.example.com")
        #expect(link.token == "aB3-_x")
        #expect(link.host == "casa.example.com")
        #expect(link.text == "https://casa.example.com/invite#aB3-_x")

        for pasted in [
            "  https://casa.example.com/invite#aB3-_x\n",
            "Ecco il link: <https://casa.example.com/invite#aB3-_x>.",
            "vedi https://example.org e poi https://casa.example.com/invite#aB3-_x, ciao",
        ] {
            #expect(InviteLink(pasted: pasted) == link, "\(pasted)")
        }
        // A port and a folder in front of the server are part of its address.
        let local = try #require(InviteLink(pasted: "http://127.0.0.1:3000/invite#t"))
        #expect(local.server == "http://127.0.0.1:3000")
        #expect(local.host == "127.0.0.1:3000")
        #expect(InviteLink(pasted: "https://example.com/sparagne/invite#t")?.server == "https://example.com/sparagne")
    }

    @Test("What is not an invite is none")
    func notAnInvite() {
        for pasted in [
            "", "aB3-_x", "https://casa.example.com", "https://casa.example.com/invite",
            "https://casa.example.com/invite#", "/invite#t", "casa.example.com/invite#t",
            "https:///invite#t", "https://uno due/invite#t",
            // Reads as one server and is another's.
            "https://casa.example.com@evil.example/invite#t",
        ] {
            #expect(InviteLink(pasted: pasted) == nil, "\(pasted)")
        }
    }

    @Test("The address in the settings makes the link, and is recognised however it is spelled")
    func sameServer() throws {
        let typed = try #require(URL(string: "https://casa.example.com/"))
        let link = InviteLink(server: typed, token: "t")
        #expect(link.text == "https://casa.example.com/invite#t")
        for same in ["https://casa.example.com", "HTTPS://Casa.Example.com:443/"] {
            let url = try #require(URL(string: same))
            #expect(link.isOn(url), "\(same)")
        }
        for other in [
            "http://casa.example.com", "https://casa.example.com:8443",
            "https://example.com", "https://casa.example.com/other",
        ] {
            let url = try #require(URL(string: other))
            #expect(!link.isOn(url), "\(other)")
        }
    }
}

struct InviteTests {
    /// alice, her vault on the server, and what her Share sheet drives.
    private static func alice(
        _ server: FakeServerTransport
    ) async throws -> (peer: Peer, vaultId: Uuid, invites: VaultInvites) {
        let peer = try await Peer(server: server)
        await peer.store.createVault(name: "Casa", walletName: "Cash", openingBalance: 10_000)
        await peer.engine.register(username: "alice", password: "supersecret")
        let vaultId = try #require(peer.vaultId)
        return (peer, vaultId, VaultInvites(engine: peer.engine, vaultId: vaultId))
    }

    private static func server() throws -> FakeServerTransport {
        FakeServerTransport(core: try CoreHandle.openInMemory())
    }

    @Test("Somebody with nothing but the link makes an account and has the vault")
    func newAccount() async throws {
        let server = try Self.server()
        let (alice, vaultId, invites) = try await Self.alice(server)
        await invites.create(role: .viewer)
        let link = try #require(invites.fresh?.link)
        #expect(link.hasPrefix("http://fake.test/invite#"))
        #expect(invites.entries.map(\.state) == [.pending])

        let bob = try await Peer(server: server)
        bob.account.serverURLText = ""
        let invite = InviteRedemption(engine: bob.engine)
        invite.pasted = "Casa: \(link)"
        await invite.look()
        #expect(invite.step == .signIn)
        #expect(invite.preview?.vaultName == "Casa")
        #expect(invite.preview?.invitedBy == "alice")
        #expect(invite.serverLeft == nil)
        // Looking changes nothing, here or there.
        #expect(bob.account.serverURLText.isEmpty)
        #expect(!bob.engine.isLoggedIn)

        await invite.join(username: " Bob ", password: "supersecret", registering: true)

        #expect(invite.failure == nil)
        #expect(invite.step == .joined("Casa"))
        #expect(bob.account.username == "bob")
        #expect(bob.account.serverURLText == "http://fake.test")
        #expect(bob.vaultId == vaultId)
        #expect(!bob.store.needsOnboarding)
        #expect(bob.store.isReadOnly)
        #expect(bob.store.snapshot == alice.store.snapshot)

        await invites.load()
        #expect(invites.entries.map(\.state) == [.used])
        #expect(invites.entries.first?.usedBy == "bob")
        #expect(invites.entries.first?.stateText == String(localized: "Used by \("bob")"))
    }

    @Test("Somebody logged in on the same server joins with one click")
    func sessionOnTheSameServer() async throws {
        let server = try Self.server()
        let (_, vaultId, invites) = try await Self.alice(server)
        await invites.create(role: .editor)
        let bob = try await Peer(server: server)
        await bob.engine.register(username: "bob", password: "supersecret")

        let invite = InviteRedemption(engine: bob.engine)
        invite.pasted = try #require(invites.fresh?.link)
        await invite.look()
        #expect(invite.step == .join)
        await invite.accept()
        #expect(invite.step == .joined("Casa"))
        #expect(bob.vaultId == vaultId)
        #expect(await server.role(of: "bob", inVault: vaultId) == .editor)

        // Trying one's own link, or a second one, is no failure.
        await invites.create(role: .viewer)
        invite.pasted = try #require(invites.fresh?.link)
        #expect(invite.step == .paste)
        await invite.look()
        await invite.accept()
        #expect(invite.step == .joined("Casa"))
        #expect(await server.role(of: "bob", inVault: vaultId) == .editor)
    }

    @Test("Somebody with an account logs in with the invite, and a wrong password changes nothing")
    func existingAccount() async throws {
        let server = try Self.server()
        let (_, vaultId, invites) = try await Self.alice(server)
        await invites.create(role: .editor)
        let first = try await Peer(server: server)
        await first.engine.register(username: "bob", password: "supersecret")

        let mac = try await Peer(server: server)
        mac.account.serverURLText = "https://typed.example"
        let invite = InviteRedemption(engine: mac.engine)
        invite.pasted = try #require(invites.fresh?.link)
        await invite.look()
        await invite.join(username: "bob", password: "not this one", registering: false)
        #expect(invite.failure == .init(headline: ErrorMessages.wrongCredentials, detail: nil))
        #expect(invite.step == .signIn)
        #expect(!mac.engine.isLoggedIn)
        #expect(mac.account.serverURLText == "https://typed.example")

        await invite.join(username: "bob", password: "supersecret", registering: false)
        #expect(invite.step == .joined("Casa"))
        #expect(mac.vaultId == vaultId)
        #expect(mac.account.serverURLText == "http://fake.test")
    }

    @Test("An invite that fails after the password leaves nobody logged in")
    func refusedAfterTheLogin() async throws {
        let server = try Self.server()
        let (_, _, invites) = try await Self.alice(server)
        await invites.create(role: .editor)
        let first = try await Peer(server: server)
        await first.engine.register(username: "bob", password: "supersecret")

        let mac = try await Peer(server: server)
        let invite = InviteRedemption(engine: mac.engine)
        invite.pasted = try #require(invites.fresh?.link)
        await invite.look()
        await server.expireInvites()
        await invite.join(username: "bob", password: "supersecret", registering: false)
        #expect(invite.failure?.headline == ErrorMessages.summary(for: "invite_expired"))
        #expect(!mac.engine.isLoggedIn)
        #expect(await server.callCount(method: "POST", path: "/auth/logout") == 1)
    }

    @Test("A session on another server is never sent to the invite's")
    func anotherServer() async throws {
        let server = try Self.server()
        let (_, _, invites) = try await Self.alice(server)
        await invites.create(role: .editor)
        let bob = try await Peer(server: server)
        bob.account.serverURLText = "https://other.example"
        await bob.engine.register(username: "bob", password: "supersecret")
        #expect(bob.engine.isLoggedIn)

        let text = try #require(invites.fresh?.link)
        let invite = InviteRedemption(engine: bob.engine)
        invite.pasted = text
        await invite.look()
        #expect(invite.step == .otherServer("other.example"))
        await invite.accept()
        #expect(invite.step == .otherServer("other.example"))
        let link = try #require(InviteLink(pasted: text))
        await #expect(throws: ServerError.self) { try await bob.engine.accept(link) }
        #expect(await server.callCount(method: "POST", path: "/invites/accept") == 0)

        // Logged out, it may move; the form says from where.
        await bob.engine.logOut()
        await invite.look()
        #expect(invite.step == .signIn)
        #expect(invite.serverLeft == "other.example")
    }

    @Test("Each refusal says what is wrong with the invite")
    func refusals() async throws {
        let server = try Self.server()
        let (_, _, invites) = try await Self.alice(server)
        await invites.create(role: .editor)
        let link = try #require(invites.fresh?.link)
        let bob = try await Peer(server: server)
        let invite = InviteRedemption(engine: bob.engine)

        invite.pasted = "what link?"
        #expect(invite.isNoInvite)
        await invite.look()
        #expect(invite.step == .paste)

        invite.pasted = link + "x"
        await invite.look()
        #expect(invite.failure?.headline == ErrorMessages.summary(for: "invite_invalid"))
        // Another link starts over.
        invite.pasted = link
        #expect(invite.failure == nil)
        await server.expireInvites()
        await invite.look()
        #expect(invite.failure?.headline == ErrorMessages.summary(for: "invite_expired"))
        #expect(invite.failure?.detail != nil)

        await server.setKnowsInvites(false)
        await invite.look()
        #expect(invite.failure?.headline == ErrorMessages.summary(for: "invites_unsupported"))
        await server.setOffline(true)
        await invite.look()
        #expect(invite.failure?.headline == ErrorMessages.summary(for: "offline"))
        #expect(!invite.busy)
    }

    @Test("Cancelling an invite takes its link away, and a used one says so instead")
    func revoking() async throws {
        let server = try Self.server()
        let (_, _, invites) = try await Self.alice(server)
        await invites.create(role: .editor)
        await invites.revoke(try #require(invites.entries.first))
        #expect(invites.entries.isEmpty)
        #expect(invites.fresh == nil)
        #expect(invites.failure == nil)

        await invites.create(role: .editor)
        let stale = try #require(invites.entries.first)
        let bob = try await Peer(server: server)
        await bob.engine.register(username: "bob", password: "supersecret")
        let link = try #require(invites.fresh.flatMap { InviteLink(pasted: $0.link) })
        try await bob.engine.accept(link)
        // The sheet still shows it waiting; the answer brings the truth.
        await invites.revoke(stale)
        #expect(invites.failure?.hasPrefix(ErrorMessages.summary(for: "invite_used")) == true)
        #expect(invites.entries.first?.usedBy == "bob")
    }

    @Test("A server from before invites is said to be one, and sharing by username still works")
    func oldServer() async throws {
        let server = try Self.server()
        await server.setKnowsInvites(false)
        let (alice, vaultId, invites) = try await Self.alice(server)
        await invites.load()
        #expect(invites.isUnsupported)
        #expect(invites.failure == nil)

        let bob = try await Peer(server: server)
        await bob.engine.register(username: "bob", password: "supersecret")
        try await alice.engine.setMember(vaultId: vaultId, username: "bob", role: .editor)
        #expect(await server.role(of: "bob", inVault: vaultId) == .editor)

        // Upgraded while the sheet is open.
        await server.setKnowsInvites(true)
        await invites.load()
        #expect(!invites.isUnsupported)
    }
}
