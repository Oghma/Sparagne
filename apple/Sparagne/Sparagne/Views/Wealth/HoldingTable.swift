import SwiftUI
import SparagneCore

/// Column geometry of «Investimenti»: Nome takes what is left.
private enum HoldingColumn {
    static var nameMinimum: CGFloat { Metrics.scaled(110) }
    static var kind: CGFloat { Metrics.scaled(58) }
    static var number: CGFloat { Metrics.scaled(92) }
    static var gain: CGFloat { Metrics.scaled(136) }
    static var date: CGFloat { Metrics.scaled(92) }
    static var rowHeight: CGFloat { Metrics.scaled(28) }
}

/// The «Investimenti» card of the Patrimonio tab: each position with its last
/// price, what it is worth and what it gained, the archived ones under the
/// others. Under PERSONA only the ones the person owns a share of, at that
/// share. Empty, it says how to add the first.
struct HoldingTable: View {
    let store: AppStore
    @Environment(WindowCommands.self) private var commands
    let shown: WealthShown
    let today: NaiveDate

    @State private var hovered: Uuid?

    private var rows: [HoldingRow] {
        HoldingRow.rows(store.holdings, person: shown.person, parts: shown.holdingParts, today: today)
    }

    var body: some View {
        // Nobody can add one to a vault only read.
        if !store.holdings.isEmpty || store.canWrite {
            SetupCard(title: String(localized: "Investments"), hint: hint) {
                priceControls
            } content: {
                SetupTableBody {
                    if store.holdings.isEmpty {
                        emptyState
                    } else {
                        header
                        ForEach(rows) { row in
                            holdingRow(row)
                        }
                    }
                    if store.canWrite { newRow }
                }
            }
        }
    }

    private var hint: String? {
        guard !store.holdings.isEmpty else { return nil }
        return shown.isPerson
            ? String(localized: "at the last price known \u{00B7} at their share")
            : String(localized: "at the last price known")
    }

    /// «Aggiorna prezzi», where there is a price to ask for.
    @ViewBuilder
    private var priceControls: some View {
        let services = HoldingRow.services(store.holdings)
        if store.canWrite, !services.isEmpty {
            let failed = store.holdingPrices.failed.intersection(services)
            if !failed.isEmpty {
                Text(String(localized: "prices not updated"))
                    .font(Face.ui(11.5))
                    .foregroundStyle(Ink.warning)
                    .explained(WealthHint.pricesFailed(failed))
            }
            Button(String(localized: "Update prices")) {
                Task { await store.updateHoldingPrices(isAsked: true) }
            }
            .buttonStyle(.chrome(.ghost, small: true))
            .disabled(store.holdingPrices.isUpdating)
            .explained(WealthHint.updatePrices)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "A coin: look it up by its symbol, and its price comes by itself once a day."))
            Text(String(localized: "An ETF or a share: look it up by its ISIN and choose a listing in euros, and its price comes by itself too."))
            Text(String(localized: "Anything else: type the price, and type it again when you want it up to date."))
        }
        .font(Face.row)
        .foregroundStyle(Ink.text2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Metrics.cellPad)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        SetupHeaderRow(accessibilityHeader: true) {
            Text(String(localized: "Name")).tableCell(minWidth: HoldingColumn.nameMinimum)
            Text(String(localized: "Kind")).tableCell(width: HoldingColumn.kind)
            Text(String(localized: "Quantity")).tableCell(width: HoldingColumn.number, alignment: .trailing)
                .explained(WealthHint.holdingQuantity)
            Text(String(localized: "Price")).tableCell(width: HoldingColumn.number, alignment: .trailing)
                .explained(WealthHint.holdingPrice)
            Text(String(localized: "Value")).tableCell(width: HoldingColumn.number, alignment: .trailing)
                .explained(WealthHint.holdingValue)
            Text(String(localized: "Invested")).tableCell(width: HoldingColumn.number, alignment: .trailing)
                .explained(WealthHint.invested)
            Text(String(localized: "Gain or loss")).tableCell(width: HoldingColumn.gain, alignment: .trailing)
                .explained(WealthHint.gain)
            Text(String(localized: "Updated")).tableCell(width: HoldingColumn.date)
                .explained(WealthHint.priceDate)
            Text(verbatim: "").tableCell(width: SetupColumn.action)
        }
    }

    // MARK: - An investment

    private func holdingRow(_ row: HoldingRow) -> some View {
        let holding = row.holding
        let details = holding.details
        let ink = holding.archived ? Ink.text3 : Ink.text
        let side = holding.archived ? Ink.text3 : Ink.text2
        return SetupRow(highlighted: hovered == row.id, height: HoldingColumn.rowHeight) {
            HStack(spacing: 6) {
                Text(details.name).foregroundStyle(ink).lineLimit(1)
                if holding.archived {
                    SetupTag(text: String(localized: "home.archived", defaultValue: "archived")).help(WealthHint.archived)
                }
            }
            .help(HoldingRow.identity(holding))
            .tableCell(minWidth: HoldingColumn.nameMinimum, hitTestable: true)
            Text(HoldingRow.kind(details.holdingKind))
                .foregroundStyle(side)
                .tableCell(width: HoldingColumn.kind, hitTestable: true)
            number(ExactNumber.shown(holding.quantity), side)
            number(holding.price.map { ExactNumber.shownPrice($0.price) }, side)
            HStack(spacing: 5) {
                Text(row.value.map(LedgerMoney.bare) ?? TransactionRow.placeholder)
                    .fontWeight(.semibold)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                if let share = row.share, share < AllocationPercent.full {
                    SetupTag(text: OwnersText.percent(share)).help(ControlHint.personShare)
                }
            }
            .tableCell(width: HoldingColumn.number, alignment: .trailing, hitTestable: true)
            number(row.invested.map(LedgerMoney.bare), side)
            Text(HoldingRow.gain(row.gain, of: row.invested))
                .foregroundStyle((row.gain ?? 0) < 0 && !holding.archived ? Ink.negative : ink)
                .lineLimit(1)
                .tableCell(width: HoldingColumn.gain, alignment: .trailing, hitTestable: true)
            HStack(spacing: 4) {
                Text(holding.price.map { RecurringDayText.short($0.date, today: today) } ?? TransactionRow.placeholder)
                    .foregroundStyle(row.isStale ? Ink.warning : side)
                    .lineLimit(1)
                if row.isStale {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 10))
                        .foregroundStyle(Ink.warning)
                }
                if row.lacksListing, store.canWrite {
                    SetupIconButton(
                        symbol: "link", help: WealthHint.linkPrice, label: String(localized: "Link a price\u{2026}")
                    ) {
                        edit(holding)
                    }
                }
            }
            .help(ifAny: row.priceNote)
            .tableCell(width: HoldingColumn.date, hitTestable: true)
            SetupArchiveCell(
                name: details.name, archived: holding.archived, shown: hovered == row.id && store.canWrite,
                archiveHelp: WealthHint.archiveHolding
            ) {
                toggleArchived(holding)
            }
        }
        .font(Face.row)
        .onTapGesture(count: 2) { edit(holding) }
        .hoverId($hovered, row.id)
        .contextMenu { menu(row) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(details.name)
        .accessibilityValue(row.spoken)
        .accessibilityActions {
            if store.canWrite {
                if !holding.archived {
                    Button(String(localized: "Edit\u{2026}")) { edit(holding) }
                }
                if row.lacksListing {
                    Button(String(localized: "Link a price\u{2026}")) { edit(holding) }
                }
                Button(holding.archived ? String(localized: "Restore") : String(localized: "Archive")) {
                    toggleArchived(holding)
                }
                Button(String(localized: "Delete")) { delete(holding) }
            }
        }
    }

    /// A figure cut short by its column is whole in the tooltip.
    private func number(_ text: String?, _ ink: Color) -> some View {
        Text(text ?? TransactionRow.placeholder)
            .foregroundStyle(ink)
            .lineLimit(1)
            .help(ifAny: text)
            .tableCell(width: HoldingColumn.number, alignment: .trailing, hitTestable: true)
    }

    private func edit(_ holding: HoldingView) {
        guard store.canWrite, !holding.archived else { return }
        commands.send(.editHolding(holding.id))
    }

    private func toggleArchived(_ holding: HoldingView) {
        Task { await store.setHoldingArchived(holding, !holding.archived) }
    }

    private func delete(_ holding: HoldingView) {
        Task { await store.deleteHolding(holding) }
    }

    @ViewBuilder
    private func menu(_ row: HoldingRow) -> some View {
        let holding = row.holding
        if store.canWrite {
            if holding.archived {
                Button(String(localized: "Restore")) { toggleArchived(holding) }
            } else {
                Button(String(localized: "Edit\u{2026}")) { edit(holding) }
                if row.lacksListing {
                    Button(String(localized: "Link a price\u{2026}")) { edit(holding) }
                }
                Button(String(localized: "Archive")) { toggleArchived(holding) }
            }
            Divider()
            Button(String(localized: "Delete"), role: .destructive) { delete(holding) }
        }
    }

    // MARK: - The last row

    private var newRow: some View {
        SetupNewRow(title: String(localized: "New investment\u{2026}")) {
            commands.send(.newHolding)
        }
    }
}
