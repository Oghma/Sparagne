import SwiftUI

/// The PERSONA segmented control, shared by the Mastro's filter bar and the
/// top bar on the RIEPILOGO: one filter for the whole window (`store.person`),
/// so a person picked on either tab is the one the other reads.
///
/// Nothing with one person: there is nobody to filter out. The persons of
/// the rows, not the vault's members: a member with no row would filter the
/// window down to nothing.
struct PersonSegments: View {
    @Bindable var store: AppStore

    var body: some View {
        if store.peopleInRows.count > 1 {
            SegmentedStrip(
                options: [nil] + store.peopleInRows.map(Optional.some),
                selection: $store.person,
                label: { $0 ?? String(localized: "Everyone") },
                name: String(localized: "Person"),
                explain: { person in
                    person.map { String(localized: "Only \($0)'s rows and figures, in the Ledger, the Summary and Wealth") }
                        ?? String(localized: "Everyone's rows and figures together")
                }
            )
        }
    }
}
