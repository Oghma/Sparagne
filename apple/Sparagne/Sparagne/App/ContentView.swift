import SwiftUI
import SparagneCore

/// Opens the database and hands the window to `MainWindow`; the store is shared with the menus, Settings and the app delegate.
struct ContentView: View {
    @Binding var store: AppStore?
    @Binding var engine: SyncEngine?
    @Binding var launchFailure: String?

    var body: some View {
        Group {
            if let store {
                MainWindow(store: store, engine: engine)
            } else if let launchFailure {
                ContentUnavailableView(
                    String(localized: "Sparagne could not open its database"),
                    systemImage: "externaldrive.badge.exclamationmark",
                    description: Text(launchFailure)
                )
            } else {
                ProgressView()
            }
        }
        .followsSystemContrast()
        .task { await open() }
    }

    private func open() async {
        guard store == nil, launchFailure == nil else { return }
        do {
            // Another database has no engine: nothing in it is pushed, and
            // the window has no account or sharing to offer. Its new rows are
            // signed with the name chosen for rows written offline.
            let other = LaunchOptions.database
            let core = try other.map { try CoreActor.onDisk(named: $0, author: AccountStore.loggedOutAuthor()) }
                ?? CoreActor.onDisk()
            let opened = AppStore(core: core, defaultCategories: DefaultCategories.forAppLanguage())
            if let tab = LaunchOptions.tab { opened.tab = tab }
            let sync = other == nil ? SyncEngine(core: core, store: opened, account: AccountStore()) : nil
            store = opened
            engine = sync
            // The engine adopts the account's username before the bootstrap,
            // so the first command is already signed with it, and starts the
            // first sync right after.
            await sync?.prepare()
            await opened.bootstrap()
            sync?.start()
        } catch {
            launchFailure = ErrorMessages.launchFailure(error)
        }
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
        /// The quick-add grammar and the shortcuts, from the Help menu.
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
            .overlay(alignment: .bottom) {
                if let pending = store.pendingUndo {
                    UndoToast(pending: pending) { store.undo() }
                        .padding(.bottom, 48)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .motion(.default, value: store.pendingUndo)
            // Distribuisci's own toast, for the vault on screen; the void's
            // goes first when both are up, and the history's Annulla while it
            // asks.
            .overlay(alignment: .bottom) {
                if store.pendingUndo == nil, !store.allocationConfirmingReopen,
                   let undo = store.allocationUndo, undo.vaultId == store.currentVault?.id {
                    AllocationUndoToast(undo: undo, store: store)
                        .padding(.bottom, 48)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .motion(.default, value: store.allocationUndo)
            // A move's toast, after those two.
            .overlay(alignment: .bottom) {
                if store.pendingUndo == nil, store.allocationUndo?.vaultId != store.currentVault?.id,
                   let undo = store.moveUndo, undo.vaultId == store.currentVault?.id {
                    MoveUndoToast(undo: undo, store: store)
                        .padding(.bottom, 48)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .motion(.default, value: store.moveUndo)
            // A kind change that took rows to the other list, last in line:
            // its Mostra can wait, and ⌘Z needs no toast.
            .overlay(alignment: .bottom) {
                if store.pendingUndo == nil, store.allocationUndo?.vaultId != store.currentVault?.id,
                   store.moveUndo?.vaultId != store.currentVault?.id,
                   let notice = store.kindMoveNotice, notice.vaultId == store.currentVault?.id {
                    KindMoveToast(notice: notice, store: store)
                        .padding(.bottom, 48)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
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
            .onPosted(.openManagement) { sheet = .manage }
            // Never in place of a sheet being filled in.
            .onPosted(.showHelp) { if sheet == nil { sheet = .help } }
            // The Vault menu and the palette act on the vault on screen; the
            // management sheet seeds the same sheets with the vault it shows.
            .onPosted(.newVault) { sheet = .vault }
            .onPosted(.renameVault) { if let vault = store.currentVault { sheet = .renameVault(vault) } }
            .onPosted(.deleteVault) { if let vault = store.currentVault { sheet = .deleteVault(vault) } }
            .onPosted(.leaveVault) { if let vault = store.currentVault { sheet = .leaveVault(vault) } }
            .onPosted(.importStatement) { if store.currentVault != nil { sheet = .importStatement } }
            .onPosted(.moveBetweenFlows) { if store.canWrite { sheet = .move(.flow) } }
            .onPosted(.moveBetweenWallets) { if store.canWrite { sheet = .move(.wallet) } }
            .onPosted(.newLoan) { if store.canWrite { sheet = .newLoan } }
            .onPosted(.newHome) { if store.canWrite { sheet = .asset(nil) } }
            .onReceive(NotificationCenter.default.publisher(for: .editHome)) { note in
                guard store.canWrite, let id = note.object as? Uuid, store.assets.contains(where: { $0.id == id }) else { return }
                sheet = .asset(id)
            }
            // The schedule is read; what writes, only where the vault may be
            // written.
            .onReceive(NotificationCenter.default.publisher(for: .loanSheet)) { note in
                guard let request = note.object as? LoanSheetRequest, request.stands(in: store.loans) else { return }
                if case .schedule = request {
                    sheet = .loan(request)
                } else if store.canWrite {
                    sheet = .loan(request)
                }
            }
            // A sync or another vault took the loan away under its sheet,
            // which would be left empty with no way out: it closes.
            .onChange(of: store.loans) { _, loans in
                if case .loan(let request) = sheet, !request.stands(in: loans) { sheet = nil }
            }
            // The same for a home edited elsewhere out of the vault.
            .onChange(of: store.assets) { _, assets in
                if case .asset(let id?) = sheet, !assets.contains(where: { $0.id == id }) { sheet = nil }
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
            HelpSheet()
        case .asset(nil):
            AssetSheet(store: store, asset: nil)
        case .asset(let id?):
            if let asset = store.assets.first(where: { $0.id == id }) { AssetSheet(store: store, asset: asset) }
        }
    }

    /// A loan's sheet, on the loan as it is now; nothing once it is gone (a
    /// sync, another vault).
    @ViewBuilder
    private func loanSheet(_ request: LoanSheetRequest) -> some View {
        switch request {
        case .edit(let id):
            if let loan = store.loans.first(where: { $0.id == id }) { LoanSheet(store: store, loan: loan) }
        case .addEvent(let id):
            if let loan = store.loans.first(where: { $0.id == id }) { LoanEventSheet(store: store, loan: loan) }
        case .schedule(let id):
            if let loan = store.loans.first(where: { $0.id == id }) { LoanScheduleSheet(store: store, loan: loan) }
        case .createRecurring(let id):
            if let loan = store.loans.first(where: { $0.id == id }) { LoanRecurringSheet(store: store, loan: loan) }
        }
    }
}

private extension View {
    /// `action` whenever a menu item or the palette posts `name`.
    func onPosted(_ name: Notification.Name, perform action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: name)) { _ in action() }
    }
}
