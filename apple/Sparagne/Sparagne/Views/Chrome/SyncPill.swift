import SwiftUI

/// The sync state at the end of the top bar: a dot
/// and a few words, and a popover with the account, the counts and what can
/// be done about the state. The words and the buttons come from
/// `SyncPillState`, so the Settings window says the same.
///
/// Without an engine (a demo database) it reads "Local only", and the
/// popover says the file never syncs.
struct SyncPill: View {
    let engine: SyncEngine?
    /// Requests one of `MainWindow`'s sheets: the refused changes.
    let present: (MainWindow.SheetKind) -> Void

    @State private var showsPopover = false
    /// Too narrow a window for the words: the state's shape stands for them.
    @Environment(\.isCompactWindow) private var compact

    private var explanation: String {
        String(localized: "Whether what you write has reached the server; click for the details")
    }

    var body: some View {
        let state = SyncPillState(engine: engine)
        Button {
            showsPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                StatusDot(color: Self.color(state.tone), symbol: Self.symbol(state.tone), alwaysSymbol: compact)
                    .accessibilityHidden(true)
                if !compact { Text(state.title) }
            }
        }
        .buttonStyle(.pill(state.tone == .warning ? .warning : .neutral))
        .help(Text(verbatim: "\(state.title). \(explanation)"))
        .accessibilityLabel(String(localized: "Sync"))
        .accessibilityValue(state.title)
        .accessibilityHint(explanation)
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
            SyncPopover(state: state, engine: engine) { action in
                showsPopover = false
                if action == .review { present(.rejected) }
            }
        }
    }

    static func color(_ tone: SyncPillState.Tone) -> Color {
        switch tone {
        case .positive: Ink.positive
        case .active: Ink.accent
        case .muted: Ink.text3
        case .negative: Ink.negative
        case .warning: Ink.warning
        }
    }

    /// The same as a shape, for who does not go by the color.
    static func symbol(_ tone: SyncPillState.Tone) -> String {
        switch tone {
        case .positive: "checkmark"
        case .active: "arrow.triangle.2.circlepath"
        case .muted: "minus"
        case .negative: "xmark"
        case .warning: "exclamationmark.triangle.fill"
        }
    }
}

/// The card under the pill: the state in a line, the account in a few
/// rows, and the state's buttons (`SyncPillState.actions`).
private struct SyncPopover: View {
    let state: SyncPillState
    let engine: SyncEngine?
    /// Called after a button did its part, so the pill can close the
    /// popover and present a sheet if the action needs one.
    let finished: (SyncPillState.Action) -> Void

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusDot(color: SyncPill.color(state.tone), symbol: SyncPill.symbol(state.tone))
                    .accessibilityHidden(true)
                Text(state.headline)
                    .font(Face.ui(13.5, .semibold))
                    .foregroundStyle(Ink.text)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let detail = state.detail {
                Text(detail)
                    .font(Face.ui(12.5))
                    .foregroundStyle(Ink.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if state.showsAccount, let engine {
                account(engine)
            }

            if !state.actions.isEmpty {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    ForEach(state.actions, id: \.self) { action in
                        button(action)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(width: Metrics.scaled(300), alignment: .leading)
        // The popover draws the rounded card and its border; this is the
        // ground inside it, a step above the bars.
        .background(Ink.float)
        .presentationBackground(Ink.float)
    }

    private func account(_ engine: SyncEngine) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            row(String(localized: "Server"), engine.account.serverURLText)
            row(String(localized: "Account"), engine.account.username ?? "\u{2014}")
            row(
                String(localized: "Last sync"),
                engine.lastSyncAt.map { DateFormatting.relativeDayAndTime($0) } ?? "\u{2014}"
            )
            row(String(localized: "Pending"), engine.pendingCount.map { $0.formatted(.number) } ?? "\u{2014}")
        }
        .font(Face.ui(12.5))
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Hairline() }
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(Ink.text2)
                .frame(width: Metrics.scaled(86), alignment: .leading)
            Text(value)
                .foregroundStyle(Ink.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func button(_ action: SyncPillState.Action) -> some View {
        switch action {
        case .syncNow:
            Button(String(localized: "Sync Now")) {
                if let engine { Task { await engine.syncNow() } }
                finished(action)
            }
            .buttonStyle(.chrome(small: true))
            .explained(String(localized: "Send and receive the changes without waiting"))
            // A round already running would ignore a second one.
            .disabled(state == .syncing)
        case .settings:
            Button {
                SettingsNavigation.shared.pane = .account
                openSettings()
                finished(action)
            } label: {
                HStack(spacing: 5) {
                    Text(String(localized: "Account & Server\u{2026}"))
                    KeyCap(text: AppShortcut.settings.symbols)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.chrome(state == .sessionExpired ? .primary : .ghost, small: true))
            .explained(String(localized: "Open Settings on the account"), .settings)
        case .review:
            Button(String(localized: "Review")) { finished(action) }
                .buttonStyle(.chrome(.warning, small: true))
                .explained(String(localized: "Show the changes the server did not accept, and why"))
        case .connect:
            Button(String(localized: "Connect a Server\u{2026}")) {
                SettingsNavigation.shared.pane = .account
                openSettings()
                finished(action)
            }
            .buttonStyle(.chrome(.primary, small: true))
            .explained(String(localized: "Open Settings to type the server's address and log in"), .settings)
        }
    }
}
