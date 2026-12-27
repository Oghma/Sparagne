import SwiftUI
import SparagneCore

/// The line above the grid: which rows the sheet
/// shows. Direction, PERSONA, the flow (`FlowFilterMenu`), then three chips
/// for what is off by default: transfers, voided rows and the WALLET column. The month and the search are
/// in the top bar (`TopBar`), the figures in the tab bar's status line
/// (`SheetStatus`).
///
/// The chips write the store, which the menus' toggles also bind to and
/// which remembers them.
struct FilterBar: View {
    @Bindable var store: AppStore

    var body: some View {
        HStack(spacing: 8) {
            SegmentedStrip(
                options: LedgerDirection.allCases,
                selection: $store.direction,
                label: { $0.label },
                name: String(localized: "Direction"),
                tip: { direction in
                    switch direction {
                    case .expenses: String(localized: "Lists the expenses and the refunds; a new row is an expense")
                    case .income: String(localized: "Lists the incomes; a new row is an income")
                    }
                }
            )

            PersonSegments(store: store)

            FlowFilterMenu(store: store)

            Rectangle()
                .fill(Ink.line2)
                .frame(width: 1, height: 16)
                .accessibilityHidden(true)

            FilterChip(
                title: String(localized: "Transfers"),
                help: String(localized: "Also shows the moves between wallets and between flows"),
                shortcut: .showTransfers,
                isOn: $store.showTransfers
            )
            FilterChip(
                title: String(localized: "Deleted"),
                help: String(localized: "Also shows the deleted rows, struck through: Restore is in their menu"),
                shortcut: .showDeleted,
                isOn: $store.showVoided
            )
            FilterChip(
                title: String(localized: "Wallet column"),
                help: String(localized: "Adds the column of the wallet each row moved money in"),
                shortcut: .showWalletColumn,
                isOn: $store.showWalletColumn
            )

            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// A filter that is off by default (`.chip`): a dashed outline while off, a
/// solid one on the raised ground while on, so a sheet showing more than
/// usual says so at a glance.
struct FilterChip: View {
    let title: String
    /// What it adds to the sheet.
    let help: String
    let shortcut: AppShortcut
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(title)
                .font(Face.ui(11.5))
                .foregroundStyle(isOn ? Ink.text : Ink.text3)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: Metrics.scaled(22))
                .background(Capsule().fill(isOn ? Ink.raised : Color.clear))
                .overlay(
                    Capsule().strokeBorder(
                        Ink.line2,
                        style: StrokeStyle(lineWidth: 1, dash: isOn ? [] : [3, 2])
                    )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .explained(help, shortcut)
    }
}
