import SwiftUI
import SparagneCore

/// «Intestato a», shared by the home and the loan sheets. One person is a
/// pop-up of the vault's people with «Più persone…» under them; several are
/// rows of a person and a percentage. With two people, typing one share sets
/// the other to what makes 100%; with three or more the last row is that
/// complement and is not typed. The draft reads the rows into basis points
/// and says what is wrong with them.
struct OwnersField: View {
    @Binding var draft: OwnersDraft
    /// Who may own a share: `AppStore.assignablePeople`.
    let people: [String]

    private var rows: [OwnersDraft.Row] { draft.rows }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if rows.count <= 1 {
                single
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    shareRow(index: index, row: row)
                }
                HStack(spacing: 10) {
                    if rows.count < Self.maxOwners, !freePeople(except: nil).isEmpty {
                        Button {
                            addPerson()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9, weight: .semibold))
                                    .accessibilityHidden(true)
                                Text(String(localized: "Add person"))
                            }
                        }
                        .buttonStyle(.chrome(.ghost, small: true))
                        .padding(.leading, -8)
                    }
                    Spacer(minLength: 4)
                    Text(sumText)
                        .font(Face.ui(11.5))
                        .foregroundStyle(Ink.text3)
                }
            }
        }
    }

    // MARK: - One person

    private var single: some View {
        let person = rows.first?.person ?? ""
        return FormMenu(
            label: String(localized: "Owned by"),
            value: person.isEmpty ? String(localized: "Choose\u{2026}") : person
        ) {
            ForEach(people, id: \.self) { name in
                Button(name) { draft.rows = [OwnersDraft.Row(person: name, percent: "100")] }
            }
            if people.count > 1 {
                Divider()
                Button(String(localized: "More people\u{2026}")) { splitInTwo() }
            }
        }
        .frame(width: 220)
    }

    /// «Più persone…»: the person shown and the next one, 50/50.
    private func splitInTwo() {
        let first = rows.first?.person.isEmpty == false ? rows[0].person : (people.first ?? "")
        let second = people.first { $0 != first } ?? ""
        draft.rows = [
            OwnersDraft.Row(person: first, percent: "50"),
            OwnersDraft.Row(person: second, percent: "50"),
        ]
    }

    // MARK: - Several people

    private func shareRow(index: Int, row: OwnersDraft.Row) -> some View {
        let isComplement = rows.count > 2 && index == rows.count - 1
        return HStack(spacing: 8) {
            FormMenu(label: String(localized: "Owner"), value: row.person.isEmpty ? String(localized: "Choose\u{2026}") : row.person) {
                ForEach(freePeople(except: row.person), id: \.self) { name in
                    Button(name) { draft.rows[index].person = name }
                }
            }
            .frame(width: 180)
            if isComplement {
                // Worked out, not typed: what the others leave.
                Text(verbatim: "\(row.percent) %")
                    .font(Face.ui(12.5))
                    .foregroundStyle(Ink.text2)
                    .frame(width: 96, alignment: .trailing)
                    .help(String(localized: "What the others leave, to make 100%"))
            } else {
                UnitField(
                    label: String(localized: "Share of \(row.person)"),
                    text: Binding(
                        get: { draft.rows.indices.contains(index) ? draft.rows[index].percent : "" },
                        set: { typed in setPercent(typed, at: index) }
                    ),
                    unit: "%"
                )
                .frame(width: 96)
            }
            SetupIconButton(
                symbol: "xmark",
                help: String(localized: "Remove \(row.person)"),
                label: String(localized: "Remove \(row.person)"),
                symbolSize: 9,
                symbolWeight: .semibold
            ) {
                remove(at: index)
            }
        }
    }

    /// The people not on another row; `keeping` stays offered on its own row.
    private func freePeople(except keeping: String?) -> [String] {
        let taken = Set(rows.map(\.person))
        return people.filter { !taken.contains($0) || $0 == keeping }
    }

    private func addPerson() {
        guard let next = freePeople(except: nil).first else { return }
        draft.rows.append(OwnersDraft.Row(person: next, percent: "0"))
        fillComplement(after: nil)
    }

    private func remove(at index: Int) {
        guard draft.rows.indices.contains(index) else { return }
        draft.rows.remove(at: index)
        if draft.rows.count == 1 {
            draft.rows[0].percent = "100"
        } else {
            fillComplement(after: nil)
        }
    }

    private func setPercent(_ typed: String, at index: Int) {
        guard draft.rows.indices.contains(index) else { return }
        draft.rows[index].percent = typed
        fillComplement(after: index)
    }

    /// With two rows, the one not typed in (`typed`) takes what makes 100%;
    /// with more, the last one does. Nothing while a share typed does not
    /// read: the draft then says so.
    private func fillComplement(after typed: Int?) {
        guard draft.rows.count >= 2 else { return }
        let target = draft.rows.count == 2 ? (typed == 1 ? 0 : 1) : draft.rows.count - 1
        var others: UInt32 = 0
        for (index, row) in draft.rows.enumerated() where index != target {
            guard let bp = Self.basisPoints(row.percent) else { return }
            others += bp
        }
        guard others <= Self.full else { return }
        draft.rows[target].percent = Self.text(Self.full - others)
    }

    /// «Somma 100%», or what the rows make while they do not.
    private var sumText: String {
        var sum: UInt32 = 0
        for row in rows {
            guard let bp = Self.basisPoints(row.percent) else { return "" }
            sum += bp
        }
        return String(localized: "Sum \(OwnersText.percent(sum))")
    }

    // MARK: - Percentages

    static let full: UInt32 = 10_000
    /// The core takes at most eight owners.
    static let maxOwners = 8

    /// `"50"`, `"33,33"` or `"12.5 %"` in basis points; `nil` past two
    /// decimals or above 100%.
    static func basisPoints(_ text: String) -> UInt32? {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("%") { trimmed = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces) }
        let parts = trimmed.replacingOccurrences(of: ",", with: ".").split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = UInt32(parts[0].isEmpty ? "0" : parts[0]) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2, fraction.allSatisfy({ ("0"..."9").contains($0) }), !(parts[0].isEmpty && fraction.isEmpty) else { return nil }
        let cents = UInt32((fraction + "00").prefix(2)) ?? 0
        guard whole <= 100 else { return nil }
        let bp = whole * 100 + cents
        return bp <= full ? bp : nil
    }

    /// `5_000` → `"50"`, `3_334` → `"33,34"`, as a share is typed.
    static func text(_ bp: UInt32) -> String {
        let cents = bp % 100
        guard cents != 0 else { return "\(bp / 100)" }
        return "\(bp / 100),\(String(format: "%02d", cents))"
    }
}

/// What is wrong with an owners list, in the sheets' words.
enum OwnersFieldText {
    static func error(_ error: OwnersDraftError) -> String {
        switch error {
        case .count: String(localized: "A home or a loan has from 1 to 8 owners")
        case .person: String(localized: "Choose each owner once")
        case .percent: String(localized: "Type each share in percent, like 33,33")
        case .sum: String(localized: "The shares must make 100%")
        }
    }
}
