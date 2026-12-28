import Foundation

/// The Patrimonio's banking words and rules, said in a sentence on hover: the
/// same in the tables, the inspector, the sheets and the schedule.
enum WealthHint {
    static var nominalRate: String {
        String(localized: "The nominal rate (TAN): the yearly interest on the debt, without fees")
    }

    static var apr: String {
        String(localized: "The yearly cost with the bank's fees in it (TAEG): the figure to compare offers by")
    }

    static var remainingDebt: String {
        String(localized: "The capital still to pay back as of today, without the interest to come")
    }

    static var equity: String {
        String(localized: "The deed price less the debt still on the home; it can go below zero")
    }

    static var deedPrice: String {
        String(localized: "The price on the deed: it does not follow the market")
    }

    static var installmentFee: String {
        String(localized: "Paid with every installment, on top of it")
    }

    static var upfrontFees: String {
        String(localized: "Paid once at the start: they count in the APR and in the total cost")
    }

    static var totalCost: String {
        String(localized: "What the loan costs beyond the money lent: interest, fees and penalties")
    }

    static var ownersToConfirm: String {
        String(localized: "Nobody has set the owners yet: until then it is whoever created the loan")
    }

    static var variable: String {
        String(localized: "Its rate has changed at least once: the events are in the panel on the right")
    }

    static var paidOff: String {
        String(localized: "Nothing is left to pay")
    }

    static var investments: String {
        String(localized: "What the investments are worth at their last price, and what they gained on what was paid, where that is known")
    }

    static var holdingQuantity: String {
        String(localized: "How many you hold: shares, or a part of a coin, with up to twelve decimals")
    }

    static var holdingPrice: String {
        String(localized: "The last price of one, in euros")
    }

    static var holdingValue: String {
        String(localized: "The quantity at the last price: it is what counts in the net worth")
    }

    static var invested: String {
        String(localized: "What you paid for all of it, fees included if you like; without it there is no gain or loss")
    }

    static var gain: String {
        String(localized: "The value less what was invested, and how much that is in percent")
    }

    static var priceDate: String {
        String(localized: "The day of the last price; marked when it is old")
    }

    static var archiveHolding: String {
        String(localized: "Sold, or no longer followed: out of the totals, its history kept")
    }

    static var updatePrices: String {
        String(localized: "Asks for the prices that come by themselves now: the coins' to CoinGecko, the others' to Yahoo Finance. The rest are typed by hand")
    }

    static func pricesFailed(_ services: Set<PriceService>) -> String {
        String(localized: "Some prices did not come from \(PriceService.names(services)): they are the last ones known, with their dates")
    }

    static var lookUpCoin: String {
        String(localized: "Sends the symbol, or without one the name, to CoinGecko to find the coin")
    }

    static var coin: String {
        String(localized: "The coin the prices are of: look up its symbol, then choose it here")
    }

    static var lookUpListing: String {
        String(localized: "Sends the ISIN and the symbol, or without either the name, to Yahoo Finance to find where it is listed")
    }

    static var listing: String {
        String(localized: "The listing the price comes from, in euros: look it up, then choose it here")
    }

    static var unlinkPrice: String {
        String(localized: "Its price stops coming by itself: from then on you type it")
    }

    static var linkPrice: String {
        String(localized: "Its price can come by itself: look up its ISIN and choose a listing")
    }

    static var archived: String {
        String(localized: "Out of the totals, its history kept; it can be restored")
    }

    static var computedInstallment: String {
        String(localized: "Worked out from the amount, the rate and the duration")
    }

    static var contractInstallment: String {
        String(localized: "Typed as the contract has it; leave the rate empty and it is worked out from this")
    }

    static var letterInstallment: String {
        String(localized: "Typed as the bank's letter has it")
    }
}
