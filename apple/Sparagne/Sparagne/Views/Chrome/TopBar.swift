import SwiftUI

/// The window's own top bar, in place of the system title bar and toolbar.
struct TopBar: View {
    @Bindable var store: AppStore
    let engine: SyncEngine?
    /// Owned by the window, which focuses it on ⌘F: on the tab's own field,
    /// or on the Mastro's after switching to it from the Riepilogo.
    @FocusState.Binding var searchFocused: Bool
    /// Requests one of `MainWindow`'s sheets.
    let present: (MainWindow.SheetKind) -> Void
    @Environment(WindowCommands.self) private var commands
    @Environment(\.openSettings) private var openSettings
    @Environment(\.isCompactWindow) private var compact

    /// The traffic lights are hidden in full screen, and so is their room.
    @State private var isFullScreen = false

    /// The month is what the Riepilogo and the Mastro read; the Ricorrenze
    /// and the Setup tabs are not about one.
    private var showsMonth: Bool { store.tab == .summary || store.tab == .ledger }

    /// The tabs that read PERSONA show its control where the others search:
    /// the Riepilogo, and the Patrimonio with each person's deed shares. The
    /// Mastro has its own column filter.
    static func showsPeople(on tab: LedgerTab) -> Bool {
        tab == .summary || tab == .wealth
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            VaultSelector(store: store, engine: engine, present: present)
            if let file = LaunchOptions.database {
                DemoBadge(file: file)
            }
            if showsMonth {
                Rectangle()
                    .fill(Ink.line2)
                    .frame(width: 1, height: 16)
                    .accessibilityHidden(true)
                MonthStepper(store: store)
            }
            Spacer(minLength: 12)
            switch store.tab {
            case .ledger:
                searchScope
                    .explained(String(localized: "How far the search looks: this month, this year or every month"))
                SearchField(text: $store.searchText, prompt: store.searchScope.prompt, focused: $searchFocused)
                    .explained(String(localized: "Shows only the entries that contain what you type"), .find)
            case .recurring:
                SearchField(
                    text: $store.tabFilter,
                    prompt: String(localized: "Search recurring entries"),
                    focused: $searchFocused
                )
                .explained(String(localized: "Shows only the recurring entries that contain what you type"), .find)
            case .setup:
                SearchField(
                    text: $store.tabFilter,
                    prompt: String(localized: "Search Setup"),
                    focused: $searchFocused
                )
                .explained(String(localized: "Shows only the wallets, flows and categories that contain what you type"), .find)
            case .summary, .wealth, .allocation:
                // Where the other tabs search: the Riepilogo and the
                // Patrimonio have nothing to search, and the person they read
                // is the Mastro's.
                if Self.showsPeople(on: store.tab) {
                    PersonSegments(store: store)
                }
            }
            // The pill leads to the Ricorrenze tab, where the periods are
            // decided: on that tab they are already on screen.
            if store.tab != .recurring {
                // The Mastro shows the periods themselves, among its rows.
                DuePill(store: store, brief: compact || store.tab == .ledger)
            }
            addButton
            SyncPill(engine: engine, present: present)
            // One pair, always in the corner whatever the tab.
            HStack(spacing: 0) {
                TopBarIcon(symbol: "questionmark.circle", title: String(localized: "Help"), shortcut: .help) {
                    commands.send(.showHelp)
                }
                TopBarIcon(symbol: "gearshape", title: String(localized: "Settings"), shortcut: .settings) {
                    openSettings()
                }
            }
        }
        .padding(.leading, isFullScreen ? 14 : 78)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.topBar)
        .background { background }
        .overlay(alignment: .bottom) { Hairline() }
    }

    /// How far the search looks: a menu where there is no room for the strip.
    @ViewBuilder
    private var searchScope: some View {
        if compact {
            FormPicker(
                label: String(localized: "Search in"),
                selection: $store.searchScope,
                options: SearchScope.allCases,
                title: { $0.label },
                boxed: false
            )
            .font(Face.row)
            .fixedSize()
        } else {
            SegmentedStrip(
                options: SearchScope.allCases,
                selection: $store.searchScope,
                label: { $0.label },
                name: String(localized: "Search in"),
                fixed: true
            )
        }
    }

    /// What the tab on screen adds: a row on the Riepilogo and the Mastro
    /// (there a statement's too), a template on the Ricorrenze, a one-off move on the Riparto, a loan on
    /// the Patrimonio; the Setup tab adds in its tables' own empty lines. Nothing for an account that
    /// only reads the vault, which could not save what it typed.
    ///
    /// Add opens the quick-add line (⌘K), as File ▸ Quick Add does; the
    /// others are what the Vault menu and the palette ask for, with no key
    /// cap since their menu items have no shortcut (and ⌘K adds a row, not a
    /// template).
    @ViewBuilder
    private var addButton: some View {
        if store.canWrite {
            switch store.tab {
            case .summary:
                quickAddButton
            case .ledger:
                TabActionButton(
                    symbol: "square.and.arrow.down",
                    title: String(localized: "Import\u{2026}"),
                    isIconAlone: compact
                ) {
                    commands.send(.importStatement)
                }
                .explained(String(localized: "Read the entries from a file your bank or card exports"), .importStatement)
                .accessibilityLabel(String(localized: "Import Statement\u{2026}"))
                quickAddButton
            case .recurring:
                TabActionButton(symbol: "plus", title: String(localized: "New recurring entry")) {
                    store.requestNewRecurring()
                }
                .explained(String(localized: "Create an entry that repeats, such as rent or salary"))
            case .allocation:
                // Between flows to start with; the sheet switches to the
                // wallets.
                TabActionButton(symbol: "arrow.left.arrow.right", title: String(localized: "Move\u{2026}")) {
                    commands.send(.moveBetweenFlows)
                }
                .explained(String(localized: "Move money between flows or between wallets, just this once"))
            case .wealth:
                NewWealthMenu()
                    .explained(String(localized: "Add a loan, a home or an investment"))
            case .setup:
                EmptyView()
            }
        }
    }

    private var quickAddButton: some View {
        TabActionButton(symbol: "plus", title: String(localized: "Add"), keyCap: AppShortcut.quickAdd.symbols) {
            commands.send(.focusQuickAdd)
        }
        .explained(String(localized: "Add an entry on one line, typing it or picking its parts"), .quickAdd)
    }

    /// The ground, and over it the AppKit view that the bar's empty areas
    /// hit: it drags the window and centres the traffic lights.
    private var background: some View {
        ZStack {
            Ink.bg
            WindowChrome { full in
                // Not during the view update that may have called this.
                Task { isFullScreen = full }
            }
        }
    }
}

// MARK: - The month

/// ‹ month › in one bordered group, and Today when the month on screen is another.
struct MonthStepper: View {
    let store: AppStore

    private var isCurrent: Bool { store.month == MonthKey(Date()) }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                step("chevron.left", months: -1)
                Text(store.month.title())
                    .font(Face.ui(12.5, .semibold))
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .frame(minWidth: Metrics.scaled(104))
                    // The page's title for VoiceOver: the month everything
                    // below is about.
                    .accessibilityAddTraits(.isHeader)
                    .help(String(localized: "The month the figures and the entries are about"))
                step("chevron.right", months: 1)
            }
            .frame(height: Metrics.control)
            .background(Ink.card, in: shape)
            .overlay(shape.strokeBorder(Ink.line2, lineWidth: 1))

            if !isCurrent {
                Button(String(localized: "Today")) {
                    store.month = MonthKey(Date())
                }
                .buttonStyle(.chrome(.ghost))
                .explained(String(localized: "Go back to this month"))
            }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7) }

    private func step(_ symbol: String, months: Int) -> some View {
        let item: AppShortcut = months < 0 ? .previousMonth : .nextMonth
        return Button {
            store.month = store.month.adding(months: months)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Ink.text2)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The chevron alone reads as "go back" / "forward"; the menu items'
        // names say what they step.
        .help(item.tip(item.title))
        .accessibilityLabel(item.title)
    }
}

// MARK: - Search

/// The tab's search, in the bar so it stays put while the filters below change; esc clears it.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(Ink.text3)
                .accessibilityHidden(true)
            TextField(
                text: $text,
                prompt: Text(prompt).foregroundStyle(Ink.text3)
            ) {
                Text(prompt)
            }
            .textFieldStyle(.plain)
            .font(Face.row)
            .foregroundStyle(Ink.text)
            .focused($focused)
            // esc clears and drops focus; ⌘F (the menu) focuses it again.
            .onExitCommand {
                text = ""
                focused = false
            }
            // The menu item says the shortcut to VoiceOver already.
            KeyCap(text: AppShortcut.find.symbols)
                .accessibilityHidden(true)
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(minWidth: 130, idealWidth: 280, maxWidth: 280)
        .frame(height: Metrics.control)
        .background(Ink.card, in: shape)
        .overlay(shape.strokeBorder(focused ? Ink.accent.opacity(0.6) : Ink.line2, lineWidth: 1))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7) }
}

// MARK: - Due and add

/// "3 da confermare", for an account that may confirm them: it opens the Ricorrenze tab.
struct DuePill: View {
    let store: AppStore
    /// The number alone, the words in the tooltip.
    let brief: Bool

    private var explanation: String { String(localized: "Recurring entries that fell due; click to record or skip them") }

    var body: some View {
        let count = store.actionableDueCount
        if count > 0 {
            Button {
                store.tab = .recurring
            } label: {
                HStack(spacing: 6) {
                    StatusDot(color: Ink.accent)
                        .accessibilityHidden(true)
                    Text(brief ? count.formatted(.number) : CountText.toConfirm(count))
                }
            }
            .buttonStyle(.pill(.accent))
            .help(Text(verbatim: "\(CountText.toConfirm(count)). \(explanation)"))
            .accessibilityHint(explanation)
            .accessibilityLabel(CountText.toConfirm(count))
        }
    }
}

/// «Nuovo» on the Patrimonio: a loan, a home or an investment, as the Vault
/// menu and the palette offer them.
private struct NewWealthMenu: View {
    @Environment(WindowCommands.self) private var commands
    var body: some View {
        Menu {
            Button(String(localized: "New loan\u{2026}")) {
                commands.send(.newLoan)
            }
            Button(String(localized: "New home\u{2026}")) {
                commands.send(.newHome)
            }
            Button(String(localized: "New investment\u{2026}")) {
                commands.send(.newHolding)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
                Text(String(localized: "wealth.new", defaultValue: "New"))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.chrome())
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// What the tab on screen adds, at the trailing end of the bar.
private struct TabActionButton: View {
    let symbol: String
    let title: String
    var keyCap: String?
    /// The symbol without the title, which the caller's tooltip then says.
    var isIconAlone = false
    let action: () -> Void
    @Environment(\.isCompactWindow) private var compact

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
                if !isIconAlone { Text(title) }
                if let keyCap, !compact {
                    // The menu item says the shortcut to VoiceOver already.
                    KeyCap(text: keyCap)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.chrome())
    }
}

/// A symbol of the bar's corner, in every tab; its name and keys are in the
/// tooltip.
private struct TopBarIcon: View {
    let symbol: String
    let title: String
    let shortcut: AppShortcut
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(Ink.text2)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shortcut.tip(title))
        .accessibilityLabel(title)
    }
}
