import Foundation

/// One line of the empty Riepilogo's checklist (`FirstStepsCard`).
struct FirstStep: Identifiable, Equatable, Sendable {
    enum Kind: Hashable, Sendable {
        case addRow
        case importStatement
        case createFlows
        case connectServer
    }

    let kind: Kind
    let isDone: Bool

    var id: Kind { kind }

    /// The steps in their order. The first two are never done: either one
    /// gives the vault its first activity, and the checklist goes. No server
    /// to connect in a demo database, where `isLoggedIn` is `nil`.
    static func list(hasFlows: Bool, isLoggedIn: Bool?) -> [FirstStep] {
        var steps = [
            FirstStep(kind: .addRow, isDone: false),
            FirstStep(kind: .importStatement, isDone: false),
            FirstStep(kind: .createFlows, isDone: hasFlows),
        ]
        if let isLoggedIn { steps.append(FirstStep(kind: .connectServer, isDone: isLoggedIn)) }
        return steps
    }
}
