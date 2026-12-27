import SwiftUI
import SparagneCore

/// The Ricorrenze tab: what is due, what is coming and the templates, beside the picked one's inspector.
struct RecurringTab: View {
    let store: AppStore

    /// The user's pick in the table. `nil` until there is one, and then the
    /// inspector shows the first template (`shown`), or how to make one, so
    /// the layout never jumps between a tab with an inspector and one
    /// without.
    @State private var picked: RecurringSelection?
    /// Every pick, the same template again included (`SidePanelLayout.picks`).
    @State private var picks = 0
    /// The day everything on the tab counts from. Taken again when the
    /// calendar day turns and whenever the due list changes, so a tab left
    /// open past midnight does not keep counting from yesterday.
    @State private var today = CoreDate.day(Date())
    /// The table's Prossima per template (`AppStore.nextRecurring`), worked
    /// out with the agenda rather than by each row as it draws.
    @State private var next: [Uuid: RecurringNext] = [:]
    /// What "Duplicate" in the inspector's menu hands to create mode: the
    /// new template's first draft. `nil` for a blank one.
    @State private var seed: RecurringDraft?

    static var inspectorWidth: CGFloat { Metrics.scaled(340) }

    var body: some View {
        SidePanelLayout(width: Self.inspectorWidth, picks: picks) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    DueRecurringCard(store: store, today: today)
                    RecurringAgendaCard(store: store)
                    RecurringTemplateTable(store: store, today: today, next: next, selection: shown) {
                        seed = nil
                        picked = $0
                        picks += 1
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } side: {
            inspector
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: store.currentVault?.id) {
            refreshToday()
        }
        // The agenda and the table's next dates are worked out again
        // whenever the templates, the due list or the day change: a save, a
        // period recorded, a sync, midnight.
        .task(id: AgendaInputs(templates: store.recurringTemplates, pending: store.pendingRecurringItems, today: today)) {
            await store.loadUpcomingRecurring(today: today)
            next = store.nextRecurring(today: today)
        }
        // The core works the due list out from its own clock: when it moves,
        // the day may have too.
        .onChange(of: store.pendingRecurringItems) { _, _ in refreshToday() }
        // Midnight: the calendar's own message, awaited on the main actor
        // that `today` belongs to.
        .task {
            for await _ in NotificationCenter.default.messages(of: Calendar.self, for: .calendarDayChanged) {
                refreshToday()
            }
        }
        // Nuova ricorrenza…: asked for before the tab was on screen, or while
        // it is.
        .onAppear(perform: takeCreateRequest)
        .onChange(of: store.newRecurringRequested) { _, requested in
            if requested { takeCreateRequest() }
        }
        // «Apri ricorrenza» from a loan: the same, for a template.
        .onAppear(perform: takeFocus)
        .onChange(of: store.recurringFocus) { _, focus in
            if focus != nil { takeFocus() }
        }
        // Another vault: the pick named a template of the vault that is gone.
        .onChange(of: store.currentVault?.id) { _, _ in picked = nil }
    }

    private func refreshToday() {
        today = CoreDate.day(Date())
    }

    // MARK: - Selection

    /// What the inspector shows: the pick while it still exists, else the
    /// first template, else nothing: a vault with none is told what one is
    /// for before the form asks for it.
    private var shown: RecurringSelection? {
        let templates = store.recurringTemplatesInTableOrder
        switch picked {
        case .template(let id) where templates.contains(where: { $0.id == id }):
            return picked
        case .new where store.canWrite:
            return .new
        default:
            return templates.first.map { RecurringSelection.template($0.id) }
        }
    }

    @ViewBuilder
    private var inspector: some View {
        switch shown {
        case .template(let id):
            if let template = store.recurringTemplates.first(where: { $0.id == id }) {
                RecurringInspector(
                    store: store,
                    template: template,
                    today: today,
                    duplicate: { draft in
                        seed = draft
                        picked = .new
                    }
                ) { copy in
                    // A kind change: its copy takes the archived template's place.
                    if let copy { picked = .template(copy) }
                }
                .id(RecurringSelection.template(id))
            }
        case .new:
            RecurringInspector(store: store, template: nil, seed: seed, today: today) { created in
                seed = nil
                picked = created.map(RecurringSelection.template)
            }
            .id(RecurringSelection.new)
        case nil:
            InspectorEmptyState(
                title: String(localized: "No recurring templates"),
                text: String(localized: "Rent, salary, subscriptions: a template proposes each period when it falls due, and you record it in a click.")
            ) {
                if store.canWrite {
                    Button(String(localized: "New recurring entry\u{2026}")) { store.requestNewRecurring() }
                }
            }
        }
    }

    // MARK: - Nuova ricorrenza…

    /// Takes `AppStore.newRecurringRequested` once, wherever it came from.
    private func takeCreateRequest() {
        guard store.newRecurringRequested else { return }
        store.newRecurringRequested = false
        if store.canWrite {
            seed = nil
            picked = .new
            picks += 1
        }
    }

    /// Takes `AppStore.recurringFocus` once, wherever it came from.
    private func takeFocus() {
        guard let id = store.recurringFocus else { return }
        store.recurringFocus = nil
        seed = nil
        picked = .template(id)
        picks += 1
    }
}

/// What the agenda is built from, as one value for `.task(id:)`.
private struct AgendaInputs: Equatable {
    let templates: [RecurringView]
    let pending: [PendingRecurring]
    let today: NaiveDate
}
