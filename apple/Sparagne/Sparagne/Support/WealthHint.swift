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

    // MARK: Purchases, sales and savings plans

    static var derivedQuantity: String {
        String(localized: "It follows from the purchases and sales in the panel on the right: change those")
    }

    static var derivedInvested: String {
        String(localized: "What the ones you hold cost, fees included: a sale takes away its part at the average cost. It follows from the purchases and sales in the panel on the right")
    }

    static var realised: String {
        String(localized: "What the sales brought in over the average cost of what they sold, fees off")
    }

    static var opening: String {
        String(localized: "What you held before the first purchase or sale written here: they count on top of it")
    }

    static var addOperation: String {
        String(localized: "Write a purchase or a sale you made at the broker: the quantity and what was invested follow. Nothing reaches the Ledger")
    }

    static var operationTotal: String {
        String(localized: "What all of it cost or brought in, the fee aside: the price of one is worked out")
    }

    static var operationPrice: String {
        String(localized: "The price of one: the total is worked out, to the nearest cent")
    }

    static var operationFee: String {
        String(localized: "What the broker charged on top of a purchase, or took off a sale; empty for none")
    }

    static var planMark: String {
        String(localized: "A savings plan buys it every month")
    }

    static var dueMark: String {
        String(localized: "Installments of its savings plan wait: a click to confirm or skip them")
    }

    static var setUpPlan: String {
        String(localized: "The amount your broker buys every month: each installment waits here to be confirmed with the quantity it bought")
    }

    static var planDay: String {
        String(localized: "From 1 to 31: a shorter month has it on its last day")
    }

    static var planStart: String {
        String(localized: "No installment falls due before it")
    }

    static var pausePlan: String {
        String(localized: "No installment falls due until you resume it; the ones waiting stay")
    }

    static var resumePlan: String {
        String(localized: "The installments of the months it was paused are skipped: the next one falls due on its day")
    }

    static var removePlan: String {
        String(localized: "Ends the plan here: the purchases it made stay")
    }

    static var reviewInstallments: String {
        String(localized: "The installments that wait, with the quantity each bought at the price of its day, to correct and confirm in one go")
    }

    static var skipInstallment: String {
        String(localized: "The broker did not make it: it waits no more")
    }

    static var reopenInstallment: String {
        String(localized: "Has it wait to be confirmed again")
    }

    static var firstDue: String {
        String(localized: "Installments of savings plans wait: a click to confirm or skip them, one investment at a time")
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
