import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The draft behind the setup tab's wallet table: what
/// a renamed row sends back and what the empty line creates. The draft is a
/// plain struct, so none of this needs a view.
struct WalletTableTests {
    private static func wallet(name: String = "Conto") -> WalletView {
        WalletView(id: UUID().uuidString, name: name, balance: 0, archived: false)
    }

    // MARK: - A renamed row

    @Test("A row nobody touched sends nothing")
    func unchangedDraft() {
        let wallet = Self.wallet()
        #expect(WalletDraft(wallet: wallet).rename(against: wallet) == nil)
    }

    @Test("A renamed row sends the trimmed name")
    func renamed() {
        let wallet = Self.wallet(name: "Conto")
        var draft = WalletDraft(wallet: wallet)
        draft.name = "  Conto BPER  "
        #expect(draft.rename(against: wallet) == "Conto BPER")
    }

    @Test("An emptied name leaves the name alone")
    func emptiedName() {
        let wallet = Self.wallet()
        var draft = WalletDraft(wallet: wallet)
        draft.name = "   "
        #expect(draft.rename(against: wallet) == nil)
    }

    // MARK: - The empty line

    @Test("An empty name is nothing to save, not an error")
    func blankLineCreatesNothing() throws {
        #expect(try WalletDraft().wallet(currency: .eur) == nil)
    }

    @Test("An empty SALDO opens the wallet at zero")
    func emptyOpeningIsZero() throws {
        var line = WalletDraft()
        line.name = "Cash"
        let entry = try #require(try line.wallet(currency: .eur))
        #expect(entry.name == "Cash")
        #expect(entry.opening == 0)
    }

    @Test("A SALDO that does not parse is an error, not a zero")
    func badOpening() {
        var line = WalletDraft()
        line.name = "Cash"
        line.opening = "dieci"
        #expect(throws: (any Error).self) { try line.wallet(currency: .eur) }
    }

    @Test("SALDO reads an amount as the window writes it, below zero too")
    func openingAsShown() throws {
        let amounts: [(String, Int64)] = [
            ("2.448,53", 244_853), ("1.400", 140_000), ("-4.250,00", -425_000), ("12,50", 1_250), ("12.50", 1_250),
        ]
        for (text, amount) in amounts {
            var line = WalletDraft()
            line.name = "Cash"
            line.opening = text
            #expect(try line.wallet(currency: .eur)?.opening == amount, "\(text)")
        }
    }

    @Test("The empty line creates the wallet and its opening goes to Unallocated")
    func newLineCreates() async throws {
        let store = try await TestStore.make()
        var line = WalletDraft()
        line.name = "  Carta  "
        line.opening = "-250,00"

        let entry = try #require(try line.wallet(currency: store.currency))
        #expect(entry.name == "Carta")
        #expect(entry.opening == -25_000)

        await store.createWallet(name: entry.name, openingBalance: entry.opening)
        #expect(store.presentedError == nil)

        let created = try TestStore.wallet("Carta", in: store)
        #expect(created.balance == -25_000)
        // A card that starts in debt takes it out of Unallocated.
        let unallocated = try TestStore.unallocated(in: store)
        #expect(unallocated.balance == 100_000 - 25_000)
    }

    @Test("The total row adds up every wallet, a card in debt taking its share off")
    func total() {
        let wallets = [
            WalletView(id: "conto", name: "Conto", balance: 100_000, archived: false),
            WalletView(id: "carta", name: "Carta", balance: -25_000, archived: false),
        ]
        #expect(SetupFigures.total(of: wallets) == 75_000)
        #expect(SetupFigures.total(of: []) == 0)
    }

    @Test("The rename reaches the core")
    func renameReachesTheStore() async throws {
        let store = try await TestStore.make()
        let wallet = try TestStore.wallet("Conto", in: store)
        var draft = WalletDraft(wallet: wallet)
        draft.name = "Conto BPER"

        let name = try #require(draft.rename(against: wallet))
        await store.perform(.renameWallet(walletId: wallet.id, name: name))
        #expect(store.presentedError == nil)
        #expect(store.wallets.first { $0.id == wallet.id }?.name == "Conto BPER")
    }
}
