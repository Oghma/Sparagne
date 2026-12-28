import Foundation
import Observation
import SparagneCore

/// The investments' prices on their way from the price services, and when
/// each was last asked for.
@Observable
final class HoldingPriceUpdater {
    /// Changed by the tests alone.
    @ObservationIgnored var sources: [PriceService: any PriceSource] = [
        .coinGecko: CoinPrices.live, .yahoo: YahooPrices.live,
    ]
    private var rounds = 0
    var isUpdating: Bool { rounds > 0 }
    /// The services whose last round left a price without an answer: said
    /// beside the button, never on an alert. The prices on screen stay, with
    /// their dates.
    private(set) var failed: Set<PriceService> = []
    /// When each price last had an answer, since the launch.
    @ObservationIgnored private var asked: [PriceKey: Date] = [:]

    /// How long an answer lasts before the tab asks again by itself.
    static let interval: TimeInterval = 4 * 60 * 60

    /// The prices to ask for: every one of `holdings` when the user asks, else
    /// the ones not of today yet that no answer came for in the last hours.
    func due(_ holdings: [HoldingView], today: NaiveDate, now: Date, isAsked: Bool) -> Set<PriceKey> {
        Set(holdings.compactMap { holding in
            guard !holding.archived, let key = holding.details.priceKey else { return nil }
            if isAsked { return key }
            guard (holding.price?.date ?? "") < today else { return nil }
            return asked[key].map { now.timeIntervalSince($0) >= Self.interval } ?? true ? key : nil
        })
    }

    /// The prices of `keys` that came, each service asked beside the others.
    func fetch(_ keys: Set<PriceKey>, today: NaiveDate, now: Date) async -> [PriceKey: DatedPrice] {
        guard !keys.isEmpty else { return [:] }
        rounds += 1
        defer { rounds -= 1 }
        var prices: [PriceKey: DatedPrice] = [:]
        await withTaskGroup(of: (PriceService, PriceAnswer).self) { group in
            for (service, keys) in Dictionary(grouping: keys, by: \.service) {
                guard let source = sources[service] else { continue }
                let ids = keys.map(\.id).sorted()
                group.addTask {
                    do {
                        return (service, try await source.prices(of: ids, today: today))
                    } catch {
                        return (service, PriceAnswer(failures: Dictionary(uniqueKeysWithValues: ids.map { ($0, error) })))
                    }
                }
            }
            for await (service, answer) in group {
                for key in keys where key.service == service && answer.failures[key.id] == nil {
                    asked[key] = now
                    prices[key] = answer.prices[key.id]
                }
                if let error = answer.failures.values.first {
                    CoreLog.failed("the prices of \(service.name)", error, in: .app)
                    failed.insert(service)
                } else {
                    failed.remove(service)
                }
            }
        }
        return prices
    }

    /// The price to write for `holding`, if any: at most one a day by itself,
    /// and only when its value moved, or when the one held is about to be
    /// marked old. Asked by the user, the one of the same day is replaced
    /// too; one of a later day, typed after the market closed, never.
    static func write(_ price: DatedPrice, for holding: HoldingView, isAsked: Bool) -> HoldingPrice? {
        let new = HoldingPrice(date: price.date, price: price.price, source: .priceService)
        guard let held = holding.price else { return new }
        guard held.date < price.date || (isAsked && held.date == price.date) else { return nil }
        let moved = ExactNumber.cents(holding.details.quantity, at: price.price) != holding.value
        let ageing = NaiveDay.adding(1, to: held.date).map { $0 < price.date } ?? (held.date < price.date)
        return moved || ageing ? new : nil
    }
}
