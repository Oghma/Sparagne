import Foundation
import Observation
import SparagneCore

/// The coins' prices on their way from the price service, and when each was
/// last asked for.
@Observable
final class HoldingPriceUpdater {
    /// Changed by the tests alone.
    @ObservationIgnored var service = CoinPrices.live
    private(set) var isUpdating = false
    /// The last round got no answer: said beside the button, never on an
    /// alert. The prices on screen stay, with their dates.
    private(set) var failed = false
    /// When each coin last had an answer, since the launch.
    @ObservationIgnored private var asked: [String: Date] = [:]

    /// How long an answer lasts before the tab asks again by itself.
    static let interval: TimeInterval = 4 * 60 * 60

    /// The coins to ask for: every one of `holdings` when the user asks, else
    /// the ones without a price of today that no answer came for in the last
    /// hours.
    func due(_ holdings: [HoldingView], today: NaiveDate, now: Date, isAsked: Bool) -> [String] {
        let coins = holdings.filter { holding in
            guard !holding.archived, let coin = holding.details.coinId else { return false }
            if isAsked { return true }
            guard (holding.price?.date ?? "") < today else { return false }
            return asked[coin].map { now.timeIntervalSince($0) >= Self.interval } ?? true
        }
        return Set(coins.compactMap(\.details.coinId)).sorted()
    }

    /// The service's prices of `coins`, or `nil` when it did not answer or
    /// another round is still out.
    func fetch(_ coins: [String], now: Date) async -> [String: ExactDecimal]? {
        guard !coins.isEmpty, !isUpdating else { return nil }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let prices = try await service.prices(of: coins)
            for coin in coins { asked[coin] = now }
            failed = false
            return prices
        } catch {
            // Closing the tab cancels the round: nothing went wrong.
            guard !Task.isCancelled else { return nil }
            CoreLog.failed("the coins' prices", error)
            failed = true
            return nil
        }
    }

    /// The price to write for `holding`, if any: at most one a day by itself,
    /// and only when its value moved, or when the one held is about to be
    /// marked old. Asked by the user, today's is replaced too.
    static func write(
        _ price: ExactDecimal,
        for holding: HoldingView,
        today: NaiveDate,
        isAsked: Bool
    ) -> HoldingPrice? {
        let new = HoldingPrice(date: today, price: price, source: .priceService)
        guard let held = holding.price else { return new }
        guard held.date < today || (isAsked && held.date == today) else { return nil }
        let moved = ExactNumber.cents(holding.details.quantity, at: price) != holding.value
        let ageing = NaiveDay.adding(1, to: held.date).map { $0 < today } ?? true
        return moved || (ageing && held.date < today) ? new : nil
    }
}
