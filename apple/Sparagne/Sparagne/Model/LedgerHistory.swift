import Foundation
import SparagneCore

/// One ledger change Edit ▸ Undo can take back: what undoing and redoing it write.
struct LedgerStep: Sendable {
    /// What the Edit menu puts after "Undo" and "Redo", localized.
    let name: String
    let undo: @MainActor @Sendable () async -> Void
    let redo: @MainActor @Sendable () async -> Void

    /// The same step as the redo stack sees it.
    var reversed: LedgerStep { LedgerStep(name: name, undo: redo, redo: undo) }
}

/// A patch for one row: an edited row is one, a bulk re-categorize one per row.
struct RowPatch: Equatable, Sendable {
    let id: Uuid
    let patch: TransactionPatch
}

/// Undo and redo for the ledger, on the window's `UndoManager` beside the text fields' own.
final class LedgerHistory {
    // A step is recorded after its write went through, never inside typing. The manager is
    // synchronous and the writes are not: a handler registers the reversed step at once and
    // queues the write. A row written again under a new id (a kind change) leaves every
    // earlier step about the old one impossible, so `forget(rows:)` drops them.

    /// What a step is registered under; the handler keeps it alive while the step is on a stack.
    final class Target {
        /// Mutable because a kind change writes its rows under new ids.
        var rows: Set<Uuid>

        init(rows: Set<Uuid>) {
            self.rows = rows
        }
    }

    /// The delete the toast counts down, from the moment it is asked for. Its
    /// place on the stack is taken then and kept once it is written, below
    /// whatever was done meanwhile.
    final class PendingVoid {
        fileprivate let target = Target(rows: [])
        /// What ⌘Z does once the voids are in the core; until then it cancels
        /// them.
        fileprivate var written: LedgerStep?
        /// ⌘Z took it off the stack before it was written.
        fileprivate var spent = false
    }

    private weak var manager: UndoManager?
    /// The targets that may still be on a stack; the manager holds the only
    /// strong references, through the handlers.
    private var targets: [WeakTarget] = []
    /// What a step made again took a new id for; the steps keep the old one.
    var renamed = RenamedIds()
    /// The void waiting on the toast, if it was recorded: ⌘Z cancels it.
    private var pendingVoid: PendingVoid?

    /// The undo and redo writes, in the order the keys were pressed.
    private let writes = SerialQueue()

    /// Hands over the window's manager. A different one (another window, or
    /// the first after none) starts from an empty history.
    func attach(_ manager: UndoManager?) {
        guard manager !== self.manager else { return }
        clear()
        self.manager = manager
    }

    // MARK: - Recording

    /// Records a change that has just been written. `build` gets the step's
    /// target, so a step whose rows change on redo can say so.
    func record(rows: Set<Uuid>, _ build: (Target) -> LedgerStep) {
        let target = Target(rows: rows)
        register(build(target), on: target)
    }

    private func register(_ step: LedgerStep, on target: Target) {
        keepTrack(of: target)
        group(step.name) { manager in
            manager.registerUndo(withTarget: target) { [weak self, target] _ in
                // Registered while the manager is undoing, the reversed step
                // goes on the redo stack; while redoing, back on the undo one.
                self?.register(step.reversed, on: target)
                self?.writes.enqueue(step.undo)
            }
        }
    }

    private func keepTrack(of target: Target) {
        targets.removeAll { $0.target == nil }
        if !targets.contains(where: { $0.target === target }) { targets.append(WeakTarget(target: target)) }
    }

    /// Records the void the toast is counting down: ⌘Z while it is up does
    /// what the toast's Undo button does. Nothing to redo then: the void was
    /// never written, and voiding again is one click away. Once it is written
    /// (`voidWritten`) the same place on the stack undoes the delete.
    func recordPendingVoid(name: String, cancel: @escaping @MainActor () -> Void) {
        forgetPendingVoid()
        guard manager != nil else { return }
        let pending = PendingVoid()
        pendingVoid = pending
        keepTrack(of: pending.target)
        group(name) { manager in
            manager.registerUndo(withTarget: pending.target) { [weak self, pending] _ in
                if let step = pending.written {
                    self?.register(step.reversed, on: pending.target)
                    self?.writes.enqueue(step.undo)
                    return
                }
                pending.spent = true
                // On its way to the core, it can no longer be cancelled: its
                // step comes back once it is written.
                guard let self, pendingVoid === pending else { return }
                // Off the stack already: nothing left for `forgetPendingVoid`.
                pendingVoid = nil
                cancel()
            }
        }
    }

    /// The pending void is being written: no longer the toast's to cancel,
    /// and the caller's to end, with `voidWritten` or `drop`. `nil` when none
    /// was recorded.
    func takePendingVoid() -> PendingVoid? {
        defer { pendingVoid = nil }
        return pendingVoid
    }

    /// `pending` was written: what `build` makes is its step from now on, in
    /// the place it already has on the stack, or on top when ⌘Z was pressed
    /// while it was being written.
    func voidWritten(_ pending: PendingVoid?, rows: Set<Uuid>, _ build: (Target) -> LedgerStep) {
        guard let pending, !pending.spent else {
            record(rows: rows, build)
            return
        }
        pending.target.rows = rows
        pending.written = build(pending.target)
    }

    /// `pending` leaves no step: it was refused, or cannot be undone.
    func drop(_ pending: PendingVoid?) {
        if let pending { drop(pending.target) }
    }

    /// The step of `target` was refused: it is offered no more, either way.
    func drop(_ target: Target) {
        manager?.removeAllActions(withTarget: target)
    }

    /// One registration, one group of its own. Steps are recorded after an
    /// `await`, outside any event, where the manager's grouping by event would
    /// otherwise put two of them in whatever group happens to be open, and
    /// one ⌘Z would take back both.
    private func group(_ name: String, _ register: (UndoManager) -> Void) {
        guard let manager else { return }
        manager.beginUndoGrouping()
        register(manager)
        manager.setActionName(name)
        manager.endUndoGrouping()
    }

    // MARK: - Forgetting

    /// The toast was dismissed by its button: ⌘Z has nothing left to cancel.
    func forgetPendingVoid() {
        drop(takePendingVoid())
    }

    /// `rows` were voided for good, replaced or taken back: every earlier
    /// step about them could only be refused now, so none is offered.
    func forget(rows: Set<Uuid>) {
        // The handlers were the targets' only owners: the entries empty out
        // by themselves and `register` sweeps them.
        for target in targets.compactMap(\.target) where !target.rows.isDisjoint(with: rows) {
            manager?.removeAllActions(withTarget: target)
        }
    }

    /// Another vault is on screen: its rows are not the ones the steps name.
    func clear() {
        forgetPendingVoid()
        for target in targets.compactMap(\.target) {
            manager?.removeAllActions(withTarget: target)
        }
        targets = []
        renamed = RenamedIds()
    }

    /// Waits until every queued undo and redo has been written. The window
    /// never needs this; a test that presses ⌘Z and reads the store does.
    func settle() async {
        await writes.settle()
    }
}

/// The ids of what a step made again: the core gives each new command, and so
/// what it creates, a new id. The steps name everything by the first id it
/// had, `original`, and write to the one it has now, `current`, so the steps
/// before and after the one that made it again still find it.
nonisolated struct RenamedIds: Equatable, Sendable {
    private var currents: [Uuid: Uuid] = [:]
    private var originals: [Uuid: Uuid] = [:]

    func current(_ id: Uuid) -> Uuid { currents[id] ?? id }
    func original(_ id: Uuid) -> Uuid { originals[id] ?? id }

    /// `original` was made again as `new`.
    mutating func rename(_ original: Uuid, to new: Uuid) {
        currents[original] = new
        originals[new] = original
    }
}

/// A target the history does not keep alive by itself.
private struct WeakTarget {
    weak var target: LedgerHistory.Target?
}
