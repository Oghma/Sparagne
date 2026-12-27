import SwiftUI

/// The toast after a move between flows or wallets, whose Undo deletes its transfers together.
struct MoveUndoToast: View {
    let undo: MoveUndo
    let store: AppStore

    /// A void on its way: a second click would be refused.
    @State private var working = false

    var body: some View {
        CountdownToast(
            text: String(localized: "Moved \(LedgerMoney.bare(undo.total))"),
            undoTitle: String(localized: "allocation.undo", defaultValue: "Undo"),
            help: String(localized: "Deletes the transfers of this move, all together"),
            disabled: working,
            progress: undo.progress(at:)
        ) {
            working = true
            Task {
                await store.undoMove()
                working = false
            }
        }
        .dismissed(after: undo) { store.dismissMoveUndo(undo.id) }
    }
}
