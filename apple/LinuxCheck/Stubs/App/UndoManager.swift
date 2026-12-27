/// Foundation on Linux has no `UndoManager`: this one keeps the groups, the
/// two stacks and the action names, and opens no group on its own.
final class UndoManager {
    private struct Group {
        var name = ""
        var actions: [(target: ObjectIdentifier, run: () -> Void)] = []
    }

    private enum State { case idle, undoing, redoing }

    /// Kept for the callers: there is no run loop event to group by here.
    var groupsByEvent = true

    private var undoStack: [Group] = []
    private var redoStack: [Group] = []
    private var open: [Group] = []
    private var state = State.idle

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isUndoing: Bool { state == .undoing }
    var isRedoing: Bool { state == .redoing }
    var undoActionName: String { undoStack.last?.name ?? "" }
    var redoActionName: String { redoStack.last?.name ?? "" }

    func beginUndoGrouping() {
        open.append(Group())
    }

    func endUndoGrouping() {
        guard let group = open.popLast() else { preconditionFailure("no undo group is open") }
        guard !group.actions.isEmpty else { return }
        if let outer = open.indices.last {
            open[outer].actions.append(contentsOf: group.actions)
            if open[outer].name.isEmpty { open[outer].name = group.name }
        } else if state == .undoing {
            redoStack.append(group)
        } else {
            undoStack.append(group)
        }
    }

    func setActionName(_ name: String) {
        if let last = open.indices.last {
            open[last].name = name
        } else if let last = undoStack.indices.last {
            undoStack[last].name = name
        }
    }

    func registerUndo<Target: AnyObject>(withTarget target: Target, handler: @escaping (Target) -> Void) {
        precondition(!open.isEmpty, "must begin a group before registering undo")
        if state == .idle { redoStack.removeAll() }
        open[open.count - 1].actions.append((ObjectIdentifier(target), { [weak target] in
            if let target { handler(target) }
        }))
    }

    func undo() {
        guard let group = undoStack.popLast() else { return }
        run(group, as: .undoing)
    }

    func redo() {
        guard let group = redoStack.popLast() else { return }
        run(group, as: .redoing)
    }

    func removeAllActions() {
        undoStack.removeAll()
        redoStack.removeAll()
        open.removeAll()
    }

    func removeAllActions(withTarget target: AnyObject) {
        for stack in [\UndoManager.undoStack, \.redoStack] {
            for index in self[keyPath: stack].indices {
                self[keyPath: stack][index].actions.removeAll { $0.target == ObjectIdentifier(target) }
            }
            self[keyPath: stack].removeAll { $0.actions.isEmpty }
        }
    }

    private func run(_ group: Group, as running: State) {
        state = running
        beginUndoGrouping()
        for action in group.actions.reversed() { action.run() }
        setActionName(group.name)
        endUndoGrouping()
        state = .idle
    }
}
