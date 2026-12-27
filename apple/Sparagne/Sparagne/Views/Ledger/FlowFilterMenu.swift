import SwiftUI
import SparagneCore

/// The Mastro's flow filter in the filter bar: a pop-up of every active flow,
/// Unallocated included, in the vault's order, over "Tutti i flussi". Drawn
/// like a `FilterChip`: dashed while every flow shows, solid on the raised
/// ground with the flow's name and an ✕ that clears it while one is picked.
struct FlowFilterMenu: View {
    @Bindable var store: AppStore

    var body: some View {
        let name = store.flowFilterName
        let isOn = name != nil
        HStack(spacing: 4) {
            Menu {
                Picker(String(localized: "Flow"), selection: $store.flowFilter) {
                    Text(String(localized: "All flows")).tag(Uuid?.none)
                    Divider()
                    ForEach(store.flows, id: \.id) { flow in
                        Text(store.flowName(flow)).tag(Uuid?.some(flow.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(name.map { String(localized: "Flow: \($0)") } ?? String(localized: "Flow: all"))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .font(Face.ui(11.5))
                .foregroundStyle(isOn ? Ink.text : Ink.text3)
                .contentShape(Rectangle())
            }
            .plainMenu()
            .fixedSize()
            .accessibilityLabel(String(localized: "Flow"))
            .accessibilityValue(name ?? String(localized: "All flows"))
            .explained(String(localized: "Shows the rows of one flow only, the moves in and out of it included"))

            if isOn {
                Button {
                    store.flowFilter = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Ink.text2)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Show every flow"))
                .accessibilityLabel(String(localized: "Show every flow"))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: Metrics.scaled(22))
        .background(Capsule().fill(isOn ? Ink.raised : Color.clear))
        .overlay(
            Capsule().strokeBorder(
                Ink.line2,
                style: StrokeStyle(lineWidth: 1, dash: isOn ? [] : [3, 2])
            )
        )
    }
}
