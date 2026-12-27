import Foundation
import SparagneCore

/// What the Ricorrenze tab reads off the store, and the agenda it loads.
extension AppStore {
    /// How far ahead "Prossimi 30 giorni" looks.
    static let agendaDays = 30

    /// Every period of the running templates from the day after `today` to
    /// 30 days on, into `upcomingRecurring` (`RecurringAgenda`). Reads the
    /// templates `reload()` already loaded: the tab calls it
    /// again whenever they change, whenever the due list does, and when the
    /// day turns.
    ///
    /// `scheduleOccurrences` is pure arithmetic in the core, with no database
    /// behind it, so it runs here rather than on `CoreActor`.
    func loadUpcomingRecurring(today: NaiveDate = CoreDate.day(Date())) async {
        guard currentVault != nil else {
            tabLists.upcomingRecurring = []
            return
        }
        // A period of a zero part records nothing: it is not on the agenda.
        tabLists.upcomingRecurring = RecurringAgenda.build(
            templates: recurringTemplates,
            today: today,
            days: Self.agendaDays,
            occurrences: CoreSchedule.occurrences
        ).tiles.filter { installmentAmount(recurringId: $0.template.id, periodDate: $0.date) != 0 }
    }

    /// Prossima of every template, by id (`RecurringNext.of`), for the
    /// templates table. The tab works it out in the same task as the agenda,
    /// from the same inputs, and keeps it: each answer is a call into the
    /// core, and the table draws every row again on each hover.
    func nextRecurring(today: NaiveDate) -> [Uuid: RecurringNext] {
        let due = Dictionary(
            pendingRecurringItems.map { ($0.template.id, $0.due) },
            uniquingKeysWith: +
        )
        let next = recurringTemplates.map { template in
            (
                template.id,
                RecurringNext.of(
                    template,
                    due: due[template.id] ?? [],
                    today: today,
                    occurrences: CoreSchedule.occurrences
                )
            )
        }
        return Dictionary(next, uniquingKeysWith: { first, _ in first })
    }

    /// The table's order: the templates that run or are paused, as the core
    /// lists them, then the archived ones at the bottom, still there to be
    /// restored.
    var recurringTemplatesInTableOrder: [RecurringView] {
        recurringTemplates.filter { !$0.archived } + recurringTemplates.filter(\.archived)
    }

    /// The periods of one template still waiting for a decision, oldest first.
    func dueDates(of templateId: Uuid) -> [NaiveDate] {
        pendingRecurringItems.first { $0.template.id == templateId }?.due.sorted() ?? []
    }

    /// The periods of one template already recorded or skipped: the ones the
    /// inspector leaves out when it works out the due periods of a schedule
    /// being edited. Empty without a vault, or when the core refuses.
    func handledPeriods(of templateId: Uuid) async -> Set<NaiveDate> {
        guard let vault = currentVault else { return [] }
        let runs = await quietly("recurringRuns") {
            try await core.read { try $0.recurringRuns(vaultId: vault.id, recurringId: templateId) }
        }
        return Set((runs ?? []).map(\.periodDate))
    }

    /// The Attiva switch: pauses or resumes a template, sending `enabled`
    /// and nothing else. A paused template is never due.
    func setRecurringEnabled(_ templateId: Uuid, _ enabled: Bool) async {
        await updateRecurring(templateId, patch: RecurringPatch(enabled: enabled))
    }

    /// Whether `template` cannot record a period for want of a wallet: it
    /// has none, which the core reads as the only active wallet, and the
    /// vault has more than one (`RecurringDraft.offersAnyWallet`). The
    /// inspector and the table say so until one is picked. Not for an
    /// archived template, which records nothing anyway.
    func lacksWallet(_ template: RecurringView) -> Bool {
        !template.archived && template.walletId == nil && !RecurringDraft.offersAnyWallet(wallets: wallets.count)
    }

    /// What `lacksWallet` says in the inspector and on the table's wallet.
    static var walletNeededExplanation: String {
        String(localized: "With more than one wallet, recording it needs a wallet")
    }
}
