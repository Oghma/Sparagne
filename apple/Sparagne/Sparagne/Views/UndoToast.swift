import SwiftUI

/// The undo window after a void, which the window calls a delete: Undo puts the rows back.
struct UndoToast: View {
    let pending: PendingUndo
    let undo: () -> Void

    /// No shortcut on Undo: ⌘Z does the same through Edit ▸ Undo
    /// (`LedgerHistory.recordPendingVoid`), and one here would take ⌘Z from
    /// a cell being typed into while the toast is up.
    var body: some View {
        CountdownToast(
            text: CountText.voided(pending.ids.count),
            undoTitle: String(localized: "Undo"),
            help: String(localized: "Puts the rows back; Edit \u{25B8} Undo (\(AppShortcut.undoSymbols)) does the same, also later"),
            progress: pending.progress(at:),
            undo: undo
        )
    }
}

/// A toast that offers Undo while a bar counts its window down, on a card
/// rather than the system material, so it reads as part of the window.
struct CountdownToast: View {
    let text: String
    let undoTitle: String
    /// What the button does, and what still does it once the toast is gone.
    let help: String
    var disabled = false
    /// How much of the window has gone, 0...1, at a moment.
    let progress: (Date) -> Double
    let undo: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Panel(padding: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Text(text)
                        .font(Face.row)
                        .foregroundStyle(Ink.text)
                    Spacer(minLength: 0)
                    Button(undoTitle, action: undo)
                        .buttonStyle(.plain)
                        .font(Face.row)
                        .foregroundStyle(Ink.accent)
                        .disabled(disabled)
                        .explained(help)
                }
                // Under Reduce Motion the bar goes down a second at a time.
                TimelineView(.animation(minimumInterval: reduceMotion ? 1 : nil)) { context in
                    MeterBar(fraction: 1 - progress(context.date), tint: Ink.accent, height: 2)
                }
                .frame(width: Metrics.scaled(200))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .shadow(radius: 8, y: 2)
    }
}

extension View {
    /// Dismisses the toast once what is left of its window has gone: one
    /// drawn again, after another toast stepped aside or a trip to another
    /// vault, does not start it over.
    func dismissed<Window: UndoCountdown & Identifiable>(
        after window: Window,
        _ dismiss: @escaping @MainActor () -> Void
    ) -> some View {
        let deadline = window.deadline
        return task(id: window.id) {
            let left = max(deadline.timeIntervalSinceNow, 0)
            guard (try? await Task.sleep(for: .seconds(left))) != nil else { return }
            dismiss()
        }
    }
}
