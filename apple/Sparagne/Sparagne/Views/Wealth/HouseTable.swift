import SwiftUI
import SparagneCore

/// Column geometry of «Case»: Nome and Intestato a take what is left.
private enum HouseColumn {
    static var nameMinimum: CGFloat { Metrics.scaled(120) }
    static var value: CGFloat { Metrics.scaled(124) }
    static var date: CGFloat { Metrics.scaled(92) }
    static var ownersMinimum: CGFloat { Metrics.scaled(150) }
    static var debt: CGFloat { Metrics.scaled(112) }
    static var equity: CGFloat { Metrics.scaled(140) }
    static var rowHeight: CGFloat { Metrics.scaled(28) }
}

/// The «Case» card of the Patrimonio tab: each home at its deed price, who
/// owns it, the mortgage still owed on it and what is left of it, the
/// archived homes under the others. Under PERSONA only the homes the person
/// owns a share of, at that share. Nothing while the vault has no home: the
/// top bar's «Nuovo» adds the first.
struct HouseTable: View {
    let store: AppStore
    let shown: WealthShown
    let today: NaiveDate

    @State private var hovered: Uuid?

    /// Running homes first, then the archived ones; under PERSONA the ones
    /// the person owns a share of.
    private var homes: [AssetView] {
        let mine = store.assets.filter { asset in
            guard let person = shown.person else { return true }
            return asset.owners.contains { $0.person == person }
        }
        return mine.filter { !$0.archived } + mine.filter(\.archived)
    }

    var body: some View {
        if !store.assets.isEmpty {
            SetupCard(title: String(localized: "Homes"), hint: hint) {
                SetupTableBody {
                    header
                    ForEach(homes, id: \.id) { asset in
                        homeRow(asset)
                    }
                    if store.canWrite { newRow }
                }
            }
        }
    }

    private var hint: String {
        let base = String(localized: "deed prices \u{00B7} figures as of today, \(RecurringDayText.full(today))")
        return shown.isPerson ? "\(base) \u{00B7} \(String(localized: "at their share"))" : base
    }

    private var header: some View {
        SetupHeaderRow(accessibilityHeader: true) {
            Text(String(localized: "Name")).tableCell(minWidth: HouseColumn.nameMinimum)
            Text(String(localized: "Value (deed)")).tableCell(width: HouseColumn.value, alignment: .trailing)
            Text(String(localized: "home.column.date", defaultValue: "Date")).tableCell(width: HouseColumn.date)
            Text(String(localized: "Owned by")).tableCell(minWidth: HouseColumn.ownersMinimum)
            Text(String(localized: "Remaining debt")).tableCell(width: HouseColumn.debt, alignment: .trailing)
            Text(String(localized: "Equity in the home")).tableCell(width: HouseColumn.equity, alignment: .trailing)
            Text(verbatim: "").tableCell(width: SetupColumn.action)
        }
    }

    // MARK: - A home

    /// The figures a row shows: whole, or the person's part.
    private struct Figures {
        let value: Int64
        let debt: Int64?
        let equity: Int64?
        let share: UInt32?
    }

    private func figures(_ asset: AssetView) -> Figures {
        if shown.isPerson {
            if let part = shown.houseParts[asset.id] {
                return Figures(value: part.valuePart, debt: part.debtPart, equity: part.equityPart, share: part.shareBp)
            }
            // A home the summary does not count (archived, deed still to
            // come): the person's part of its price only.
            let share = shown.person.flatMap { OwnersText.share(of: $0, in: asset.owners) }
            let value = shown.person.flatMap { OwnersText.part(of: asset.value, owners: asset.owners, person: $0) }
            return Figures(value: value ?? asset.value, debt: nil, equity: nil, share: share)
        }
        let house = shown.houses[asset.id]
        return Figures(value: asset.value, debt: house?.debt, equity: house?.equity, share: nil)
    }

    private func homeRow(_ asset: AssetView) -> some View {
        let figures = figures(asset)
        let ink = asset.archived ? Ink.text3 : Ink.text
        let side = asset.archived ? Ink.text3 : Ink.text2
        return SetupRow(highlighted: hovered == asset.id, editing: false, height: HouseColumn.rowHeight, barInset: 4) {
            HStack(spacing: 6) {
                Text(asset.name).foregroundStyle(ink).lineLimit(1)
                if asset.archived { SetupTag(text: String(localized: "home.archived", defaultValue: "archived")) }
            }
            .tableCell(minWidth: HouseColumn.nameMinimum, hitTestable: true)
            HStack(spacing: 5) {
                Text(LedgerMoney.bare(figures.value)).foregroundStyle(ink)
                if let share = figures.share { SetupTag(text: OwnersText.percent(share)) }
            }
            .tableCell(width: HouseColumn.value, alignment: .trailing, hitTestable: true)
            Text(RecurringDayText.full(asset.acquiredOn))
                .foregroundStyle(side)
                .tableCell(width: HouseColumn.date, hitTestable: true)
            Text(OwnersText.list(asset.owners))
                .foregroundStyle(side)
                .lineLimit(1)
                .help(OwnersText.list(asset.owners))
                .tableCell(minWidth: HouseColumn.ownersMinimum, hitTestable: true)
            Text(figures.debt.map(LedgerMoney.bare) ?? TransactionRow.placeholder)
                .foregroundStyle(ink)
                .tableCell(width: HouseColumn.debt, alignment: .trailing, hitTestable: true)
            Text(figures.equity.map(LedgerMoney.bare) ?? TransactionRow.placeholder)
                .fontWeight(.semibold)
                .foregroundStyle((figures.equity ?? 0) < 0 ? Ink.negative : ink)
                .tableCell(width: HouseColumn.equity, alignment: .trailing, hitTestable: true)
            SetupArchiveCell(name: asset.name, archived: asset.archived, shown: hovered == asset.id && store.canWrite) {
                Task { await store.setAssetArchived(asset, !asset.archived) }
            }
        }
        .font(Face.row)
        .onTapGesture(count: 2) { edit(asset) }
        .hoverId($hovered, asset.id)
        .contextMenu { menu(asset) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asset.name)
        .accessibilityValue(spoken(asset, figures: figures))
        .accessibilityActions {
            if store.canWrite {
                if !asset.archived {
                    Button(String(localized: "Edit\u{2026}")) { edit(asset) }
                }
                Button(asset.archived ? String(localized: "Restore") : String(localized: "Archive")) {
                    Task { await store.setAssetArchived(asset, !asset.archived) }
                }
            }
        }
    }

    private func edit(_ asset: AssetView) {
        guard store.canWrite, !asset.archived else { return }
        NotificationCenter.default.post(name: .editHome, object: asset.id)
    }

    @ViewBuilder
    private func menu(_ asset: AssetView) -> some View {
        if store.canWrite {
            if !asset.archived {
                Button(String(localized: "Edit\u{2026}")) { edit(asset) }
                Divider()
                Button(String(localized: "Archive"), role: .destructive) {
                    Task { await store.setAssetArchived(asset, true) }
                }
            } else {
                Button(String(localized: "Restore")) { Task { await store.setAssetArchived(asset, false) } }
            }
        }
    }

    /// "Valore 250.000,00, 14 feb 2024, matteo 50% · elisa 50%, Debito
    /// residuo 152.490,96, Patrimonio nella casa 97.509,04".
    private func spoken(_ asset: AssetView, figures: Figures) -> String {
        var parts: [String] = []
        if asset.archived { parts.append(String(localized: "home.archived", defaultValue: "archived")) }
        parts.append(AccessibilityText.figure(String(localized: "Value (deed)"), amount: LedgerMoney.amount(figures.value)))
        parts.append(RecurringDayText.full(asset.acquiredOn))
        parts.append(OwnersText.list(asset.owners))
        if let debt = figures.debt {
            parts.append(AccessibilityText.figure(String(localized: "Remaining debt"), amount: LedgerMoney.amount(debt)))
        }
        if let equity = figures.equity {
            parts.append(AccessibilityText.figure(String(localized: "Equity in the home"), amount: LedgerMoney.amount(equity)))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - The last row

    private var newRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .accessibilityHidden(true)
            Text(String(localized: "New home\u{2026}"))
        }
        .font(Face.row)
        .foregroundStyle(hovered == Self.newRowId ? Ink.text2 : Ink.text3)
        .padding(.horizontal, Metrics.cellPad)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(hovered == Self.newRowId ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { NotificationCenter.default.post(name: .newHome, object: nil) }
        .hoverId($hovered, Self.newRowId)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "New home\u{2026}"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { NotificationCenter.default.post(name: .newHome, object: nil) }
    }

    /// The hover key of «Nuova casa…», which no home's id can be.
    private static let newRowId: Uuid = "new"
}
