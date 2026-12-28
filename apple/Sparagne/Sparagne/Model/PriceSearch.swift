import Foundation
import Observation
import SparagneCore

/// The coins, or the listings of a fund or a share, that the investment's
/// sheet found, for the user to say which one it is.
@Observable
final class PriceSearch {
    private(set) var isSearching = false
    private var candidates: [PriceCandidate] = []
    /// What came of the last search or choice.
    private var note: String?
    /// Whose they are: another kind of investment does not see them.
    private var service: PriceService?

    func candidates(at service: PriceService) -> [PriceCandidate] {
        self.service == service ? candidates : []
    }

    /// The line under the menu.
    func note(at service: PriceService) -> String? {
        self.service == service ? note : nil
    }

    /// Looks for each of `words`, what they find put together. The ones in
    /// euros come first; nothing is ever chosen here.
    func search(_ words: [String], at service: PriceService, on source: (any PriceSource)?) async {
        guard !words.isEmpty, !isSearching, let source else { return }
        isSearching = true
        defer { isSearching = false }
        (self.service, candidates, note) = (service, [], nil)
        var found: [PriceCandidate] = []
        var hasFailed = false
        for word in words {
            do {
                for candidate in try await source.search(word) where !found.contains(where: { $0.id == candidate.id }) {
                    found.append(candidate)
                }
            } catch {
                CoreLog.failed("a search at \(service.name)", error, in: .app)
                hasFailed = true
            }
        }
        candidates = PriceCandidate.sorted(found)
        note = Self.note(on: found, at: service, hasFailed: hasFailed)
    }

    /// Takes `candidate` into `draft`, or says why not.
    func choose(_ candidate: PriceCandidate, into draft: inout HoldingDraft) {
        note = Self.refusal(of: candidate)
        if note == nil { draft.pick(candidate) }
    }

    // MARK: - Words

    /// Why `candidate` cannot give the prices, `nil` when it can.
    static func refusal(of candidate: PriceCandidate) -> String? {
        guard !candidate.isEuro else { return nil }
        guard let currency = candidate.currency else {
            return String(localized: "The currency of \(candidate.symbol) did not come: look it up again in a minute.")
        }
        return String(localized: "\(candidate.symbol) is quoted in \(currency) and Sparagne counts in euros: choose one in EUR, like Xetra (.DE), Milan (.MI) or Amsterdam (.AS).")
    }

    private static func note(on found: [PriceCandidate], at service: PriceService, hasFailed: Bool) -> String {
        if found.isEmpty, hasFailed {
            return String(localized: "\(service.name) does not answer now. Try again in a minute, or type the price by hand.")
        }
        switch service {
        case .coinGecko:
            return found.isEmpty
                ? String(localized: "CoinGecko knows no coin by that name. You can still type its price by hand.")
                : String(localized: "Choose the coin: more than one can have the same symbol.")
        case .yahoo:
            if found.isEmpty {
                return String(localized: "Yahoo Finance knows no listing of it. Try with its ticker, or type the price by hand.")
            }
            if found.contains(where: \.isEuro) {
                return String(localized: "Choose the listing: any in EUR will do, best the exchange you buy on.")
            }
            return found.contains { $0.currency == nil }
                ? String(localized: "The currencies of some listings did not come: look it up again in a minute.")
                : String(localized: "No listing in euros. Type the symbol of one, like VWCE.DE for Xetra or VWCE.MI for Milan, and look it up again.")
        }
    }

    /// The menu's value: what has `id`, by its id alone when no search was
    /// made since.
    func title(of id: String?, at service: PriceService) -> String {
        guard let id else { return String(localized: "Choose\u{2026}") }
        return candidates(at: service).first { $0.id == id }?.chosenTitle ?? id
    }
}
