import AppKit
import SwiftUI
import SparagneCore

/// Opens the database and hands the window to `MainWindow`; the store is shared with the menus, Settings and the app delegate.
struct ContentView: View {
    @Binding var store: AppStore?
    @Binding var engine: SyncEngine?
    @Binding var launchFailure: LaunchFailure?
    /// This window's own; the menus act on the key window's.
    @State private var commands = WindowCommands()
    /// The backup this launch put in the database's place.
    @State private var restored: DatabaseRestore.Applied?
    /// Why it could not put it there, told once.
    @State private var notRestored: RestoreFromBackup.Failure?

    var body: some View {
        Group {
            if let store {
                MainWindow(store: store, engine: engine)
            } else if let launchFailure {
                switch launchFailure {
                case .notOpened(let reason): notOpened(reason)
                case .stranded(let kept): stranded(kept)
                }
            } else {
                ProgressView()
            }
        }
        .followsSystemContrast()
        .modifier(RestoreFromBackup(store: store, engine: engine, isBlocked: launchFailure?.isStranded == true, applied: $restored, failure: $notRestored))
        .environment(commands)
        .focusedSceneValue(commands)
        .task { await open() }
    }

    private func notOpened(_ reason: String) -> some View {
        ContentUnavailableView {
            Label(
                String(localized: "Sparagne could not open its database"),
                systemImage: "externaldrive.badge.exclamationmark"
            )
        } description: {
            Text(reason)
        } actions: {
            if LaunchOptions.database == nil {
                Button(String(localized: "Restore from Backup\u{2026}")) { commands.send(.restoreBackup) }
                    .buttonStyle(.chrome(.bordered))
            }
        }
    }

    /// Takes the whole window, with no way on: an entry added now would go
    /// into a new, empty database.
    private func stranded(_ kept: URL) -> some View {
        ContentUnavailableView {
            Label(
                String(localized: "Your database is not in its place"),
                systemImage: "externaldrive.badge.exclamationmark"
            )
        } description: {
            Text(DatabaseRestore.stranded(kept: kept))
                .textSelection(.enabled)
        } actions: {
            HStack(spacing: 8) {
                Button(String(localized: "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([kept])
                }
                .buttonStyle(.chrome(.bordered))
                Button(String(localized: "Quit")) { NSApp.terminate(nil) }
                    .buttonStyle(.chrome(.bordered))
            }
        }
    }

    private func open() async {
        guard store == nil, launchFailure == nil else { return }
        do {
            // Another database has no engine: nothing in it is pushed, and
            // the window has no account or sharing to offer. Its new rows are
            // signed with the name chosen for rows written offline.
            let other = LaunchOptions.database
            var failure: RestoreFromBackup.Failure?
            var applied: DatabaseRestore.Applied?
            if other == nil {
                let restore = try DatabaseRestore.ofTheApp()
                // The Sparagne that asked for the restore is still quitting.
                if restore.isScheduled, await !Relaunch.waitForOthers() {
                    launchFailure = .notOpened(String(localized: "Another Sparagne is still open, and the backup can only be restored without it. Quit both, then open Sparagne again."))
                    return
                }
                switch restore.applyScheduled() {
                case .restored(let done): applied = done
                case .notRestored(let details):
                    // The database is back as it was: it opens, and says so.
                    failure = RestoreFromBackup.Failure(text: DatabaseRestore.notRestored(details: details))
                case .stranded(let kept):
                    // Before the core, which would make an empty one.
                    launchFailure = .stranded(kept)
                    return
                case nil: break
                }
            }
            let core = try other.map { try CoreActor.onDisk(named: $0, author: AccountStore.loggedOutAuthor()) }
                ?? CoreActor.onDisk()
            let opened = AppStore(core: core, defaultCategories: DefaultCategories.forAppLanguage())
            opened.tab = LaunchOptions.tab ?? AppPreferences.shared.openingTab
            opened.searchScope = AppPreferences.shared.searchScope
            let sync = other == nil ? SyncEngine(core: core, store: opened, account: AccountStore()) : nil
            store = opened
            engine = sync
            // The engine adopts the account's username before the bootstrap,
            // so the first command is already signed with it, and starts the
            // first sync right after.
            await sync?.prepare()
            if applied != nil { await sync?.adoptRestoredDatabase() }
            await opened.bootstrap()
            sync?.start()
            restored = applied
            notRestored = failure
        } catch {
            launchFailure = .notOpened(ErrorMessages.launchFailure(error))
        }
    }
}

/// Why there is no store after a launch.
enum LaunchFailure {
    /// The reason, in words.
    case notOpened(String)
    /// The database from before a failed restore is still here, not in its
    /// place.
    case stranded(URL)

    var isStranded: Bool {
        if case .stranded = self { true } else { false }
    }
}

/// The single window: the sheet tabs, the modal sheets, the alerts and the undo toasts.
struct MainWindow: View {
    @Bindable var store: AppStore
    /// `nil` only before the database is open.
    let engine: SyncEngine?
    @State private var sheet: SheetKind?
    /// `-SparagneSheet` opens its sheet once, not again on every vault switch.
    @State private var openedLaunchSheet = false
    @Environment(\.openSettings) private var openSettings

    /// The sheets the window presents, seeded with the vault they are about.
    enum SheetKind: Identifiable {
        case vault
        case renameVault(VaultView)
        case deleteVault(VaultView)
        case share(VaultView)
        case leaveVault(VaultView)
        case rejected
        case manage
        case importStatement
        /// The same import, on a file dropped on the window.
        case importFile(URL)
        /// Move between flows or between wallets, by the side it opens on.
        case move(TargetKind)
        /// «Nuovo prestito», from the top bar, the Vault menu or the palette.
        case newLoan
        /// A loan's sheets, asked by the Patrimonio tab (`LoanSheetRequest`).
        case loan(LoanSheetRequest)
        /// «Nuova casa» with `nil`, «Modifica casa» with the home's id.
        case asset(Uuid?)
        /// «Nuovo investimento» with `nil`, «Modifica investimento» with its id.
        case holding(Uuid?)
        /// An operation, the savings plan or its installments, asked by the
        /// Patrimonio tab.
        case holdingDetail(HoldingSheetRequest)
        /// What each tab is for, the quick-add grammar and the shortcuts, from
        /// the Help menu and the top bar.
        case help

        var id: String {
            switch self {
            case .vault: "vault"
            case .renameVault(let vault): "renameVault-\(vault.id)"
            case .deleteVault(let vault): "deleteVault-\(vault.id)"
            case .share(let vault): "share-\(vault.id)"
            case .leaveVault(let vault): "leaveVault-\(vault.id)"
            case .rejected: "rejected"
            case .manage: "manage"
            case .importStatement: "importStatement"
            case .importFile(let url): "importFile-\(url.path(percentEncoded: false))"
            case .move(let side): "move-\(side)"
            case .newLoan: "newLoan"
            case .loan(let request): "loan-\(request)"
            case .asset(let id): "asset-\(id ?? "new")"
            case .holding(let id): "holding-\(id ?? "new")"
            case .holdingDetail(let request): "holding-\(request)"
            case .help: "help"
            }
        }
    }

    var body: some View {
        LedgerWindow(store: store, engine: engine, sheet: $sheet)
            // The scene hides the system title bar; the window's own top bar
            // takes its place, from the window's top edge, with the traffic
            // lights inside it (`TopBar`, `WindowChrome`).
            .ignoresSafeArea(.container, edges: .top)
            .frame(minWidth: WindowWidth.minimum, minHeight: 640)
            .preferredColorScheme(.dark)
            // Not drawn, but the Window menu lists the window by it. Only the
            // vault: AppKit lays the title bar out again on every new title,
            // and puts the zoom button back where it was for a frame.
            .navigationTitle(title)
            // One toast at a time: the void's, Distribuisci's for the vault on
            // screen (hidden while the history's Annulla asks), a move's, and
            // last a kind change that took rows to the other list (its Mostra
            // can wait, and ⌘Z needs no toast).
            .overlay(alignment: .bottom) {
                let vaultId = store.currentVault?.id
                if let pending = store.pendingUndo {
                    toast(UndoToast(pending: pending) { store.undo() })
                } else if let undo = store.allocationUndo, undo.vaultId == vaultId {
                    if !store.allocationConfirmingReopen { toast(AllocationUndoToast(undo: undo, store: store)) }
                } else if let undo = store.moveUndo, undo.vaultId == vaultId {
                    toast(MoveUndoToast(undo: undo, store: store))
                } else if let notice = store.kindMoveNotice, notice.vaultId == vaultId {
                    toast(KindMoveToast(notice: notice, store: store))
                }
            }
            .motion(.default, value: store.pendingUndo)
            .motion(.default, value: store.allocationUndo)
            .motion(.default, value: store.moveUndo)
            .motion(.default, value: store.kindMoveNotice)
            .onChange(of: store.needsOnboarding) { _, needed in
                if needed {
                    sheet = .vault
                } else if case .vault = sheet {
                    // An account's vaults arrived under the first-run sheet.
                    sheet = nil
                }
            }
            .task {
                if store.needsOnboarding { sheet = .vault }
            }
            .task(id: store.currentVault?.id) {
                openLaunchSheet()
                // Who the vault's rows may be for, as the server has it now:
                // the cache from the last round stands in meanwhile.
                await engine?.refreshMembers(ofVault: store.currentVault?.id)
            }
            .onWindowCommand(perform: run)
            // A sync or another vault took the loan away under its sheet,
            // which would be left empty with no way out: it closes.
            .onChange(of: store.loans) { _, loans in
                if case .loan(let request) = sheet, !request.stands(in: loans) { sheet = nil }
            }
            // The same for a home or an investment.
            .onChange(of: store.assets.map(\.id) + store.holdings.map(\.id)) { _, ids in
                switch sheet {
                case .asset(let id?), .holding(let id?): if !ids.contains(id) { sheet = nil }
                default: break
                }
            }
            // And for an operation, or the investment a plan is of.
            .onChange(of: store.holdings) { _, holdings in
                if case .holdingDetail(let request) = sheet, !request.stands(in: holdings) { sheet = nil }
            }
            // Back Up Database and Export All Transactions: file panels owned
            // by the exporter (`Support/VaultExporter.swift`).
            .modifier(VaultExportHandlers(store: store))
            .modifier(StatementDrop(isEnabled: store.canWrite && sheet == nil) { sheet = .importFile($0) })
            .sheet(item: $sheet) { kind in sheetBody(kind) }
            .alert(
                String(localized: "Some changes were refused"),
                isPresented: Binding(
                    get: { engine?.showsRejectedAlert ?? false },
                    set: { engine?.showsRejectedAlert = $0 }
                )
            ) {
                Button(String(localized: "Review")) { sheet = .rejected }
                Button(String(localized: "Later"), role: .cancel) {}
            } message: {
                Text(String(localized: "The server did not accept them, so they are not in your balances."))
            }
            // Titled by the error's `summary` (`AppError` is a
            // `LocalizedError`); closing it sets `presentedError` to `nil`.
            .alert(error: $store.presentedError) { error in
                // ambiguous_name: one button per candidate name, rewriting the
                // marker in quickAddText and resubmitting.
                if error.candidates.isEmpty {
                    Button(String(localized: "OK"), role: .cancel) {}
                } else {
                    ForEach(error.candidates, id: \.self) { candidate in
                        Button(candidate) { Task { await store.resolveAmbiguous(error, choosing: candidate) } }
                    }
                    Button(String(localized: "Cancel"), role: .cancel) {}
                }
            } message: { error in
                Text(error.explanation)
            }
    }

    private func toast(_ content: some View) -> some View {
        content
            .padding(.bottom, 48)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The commands that open one of the window's sheets. The Vault menu and
    /// the palette act on the vault on screen; the management sheet seeds the
    /// same sheets with the vault it shows.
    private func run(_ command: WindowCommand) {
        switch command {
        case .openManagement: sheet = .manage
        // Never in place of a sheet being filled in.
        case .showHelp: if sheet == nil { sheet = .help }
        case .newVault: sheet = .vault
        case .renameVault: if let vault = store.currentVault { sheet = .renameVault(vault) }
        case .deleteVault: if let vault = store.currentVault { sheet = .deleteVault(vault) }
        case .leaveVault: if let vault = store.currentVault { sheet = .leaveVault(vault) }
        case .importStatement: if store.currentVault != nil { sheet = .importStatement }
        case .moveBetweenFlows: if store.canWrite { sheet = .move(.flow) }
        case .moveBetweenWallets: if store.canWrite { sheet = .move(.wallet) }
        case .newLoan: if store.canWrite { sheet = .newLoan }
        case .newHome: if store.canWrite { sheet = .asset(nil) }
        case .newHolding: if store.canWrite { sheet = .holding(nil) }
        case .editHolding(let id):
            if store.canWrite, store.holdings.contains(where: { $0.id == id }) { sheet = .holding(id) }
        case .holdingSheet(let request):
            if store.canWrite, request.stands(in: store.holdings) { sheet = .holdingDetail(request) }
        case .editHome(let id):
            if store.canWrite, store.assets.contains(where: { $0.id == id }) { sheet = .asset(id) }
        case .loanSheet(let request):
            guard request.stands(in: store.loans) else { return }
            // The schedule is read; what writes, only where the vault may be
            // written.
            if case .schedule = request {
                sheet = .loan(request)
            } else if store.canWrite {
                sheet = .loan(request)
            }
        // `LedgerWindow`'s, the grid's, the exporter's and the restore's.
        case .focusQuickAdd, .openCommandPalette, .focusSearch, .exportCSV, .duplicateLastRow,
             .exportAllTransactions, .backupDatabase, .restoreBackup:
            break
        }
    }

    /// The vault's name, for the Window menu.
    private var title: String {
        store.currentVault?.name ?? String(localized: "Sparagne")
    }

    /// The sheet `-SparagneSheet` names (`LaunchOptions.sheet`), once the
    /// vault it is about is open.
    private func openLaunchSheet() {
        guard !openedLaunchSheet, let name = LaunchOptions.sheet, let vault = store.currentVault else { return }
        openedLaunchSheet = true
        switch name {
        case "settings": openSettings()
        case "vault": sheet = .vault
        case "renamevault": sheet = .renameVault(vault)
        case "deletevault": sheet = .deleteVault(vault)
        case "leavevault": sheet = .leaveVault(vault)
        case "share": sheet = .share(vault)
        case "manage": sheet = .manage
        case "importstatement": sheet = .importStatement
        case "move": if store.canWrite { sheet = .move(.flow) }
        case "movewallets": if store.canWrite { sheet = .move(.wallet) }
        case "newloan": if store.canWrite { sheet = .newLoan }
        case "newhome": if store.canWrite { sheet = .asset(nil) }
        case "newinvestment": if store.canWrite { sheet = .holding(nil) }
        case "rejected": sheet = .rejected
        case "help": sheet = .help
        default: break
        }
    }

    @ViewBuilder
    private func sheetBody(_ kind: SheetKind) -> some View {
        switch kind {
        case .vault:
            OnboardingSheet(
                isFirstRun: store.needsOnboarding,
                takenNames: VaultNaming.siblingNames(owner: store.currentAuthor, in: store.vaults),
                engine: engine
            ) { name, wallet, opening in
                Task { await store.createVault(name: name, walletName: wallet, openingBalance: opening) }
            }
            .interactiveDismissDisabled(store.needsOnboarding)
        case .renameVault(let vault):
            RenameSheet(
                title: String(localized: "Rename Vault"),
                name: vault.name,
                takenNames: VaultNaming.siblingNames(owner: vault.owner, excluding: vault.id, in: store.vaults)
            ) { name in
                Task { await store.renameVault(vault.id, name: name) }
            }
        case .deleteVault(let vault):
            DeleteVaultSheet(vault: vault) {
                Task { await store.deleteVault(vault.id) }
            }
        case .share(let vault):
            if let engine {
                ShareVaultSheet(engine: engine, vault: vault)
            }
        case .leaveVault(let vault):
            if let engine {
                LeaveVaultSheet(engine: engine, vault: vault)
            }
        case .rejected:
            if let engine {
                RejectedChangesSheet(engine: engine)
            }
        case .manage:
            ManagementSheet(store: store, engine: engine, present: { sheet = $0 })
        case .importStatement:
            StatementImportSheet(store: store, engine: engine)
        case .importFile(let url):
            StatementImportSheet(store: store, engine: engine, file: url)
        case .move(let side):
            MoveSheet(store: store, side: side)
        case .newLoan:
            LoanSheet(store: store)
        case .loan(let request):
            loanSheet(request)
        case .help:
            HelpSheet(tab: store.tab)
        case .asset(nil):
            AssetSheet(store: store, asset: nil)
        case .asset(let id?):
            if let asset = store.assets.first(where: { $0.id == id }) { AssetSheet(store: store, asset: asset) }
        case .holding(nil):
            HoldingSheet(store: store, holding: nil)
        case .holding(let id?):
            if let holding = store.holdings.first(where: { $0.id == id }) { HoldingSheet(store: store, holding: holding) }
        case .holdingDetail(let request):
            holdingSheet(request)
        }
    }

    /// One of an investment's sheets, on it as it is now.
    @ViewBuilder
    private func holdingSheet(_ request: HoldingSheetRequest) -> some View {
        if let holding = store.holdings.first(where: { $0.id == request.holdingId }) {
            switch request {
            case .operation(_, let id):
                HoldingOperationSheet(store: store, holding: holding, operation: holding.operations.first { $0.id == id })
            case .opening:
                HoldingOpeningSheet(store: store, holding: holding)
            case .plan:
                HoldingPlanSheet(store: store, holding: holding)
            case .installments:
                if let waiting = store.installments(of: holding.id) {
                    InstallmentsSheet(store: store, holding: holding, installments: waiting)
                }
            }
        }
    }

    /// A loan's sheet, on the loan as it is now; nothing once it is gone (a
    /// sync, another vault).
    @ViewBuilder
    private func loanSheet(_ request: LoanSheetRequest) -> some View {
        if let loan = store.loans.first(where: { $0.id == request.loanId }) {
            switch request {
            case .edit: LoanSheet(store: store, loan: loan)
            case .addEvent: LoanEventSheet(store: store, loan: loan)
            case .schedule: LoanScheduleSheet(store: store, loan: loan)
            case .createRecurring: LoanRecurringSheet(store: store, loan: loan)
            }
        }
    }
}
