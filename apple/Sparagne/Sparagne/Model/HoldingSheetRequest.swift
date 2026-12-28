import SparagneCore

/// One of an investment's sheets, besides «Modifica investimento», by the
/// investment's id.
enum HoldingSheetRequest: Hashable {
    /// A new purchase or sale with `nil`, else the one with this id.
    case operation(Uuid, Uuid?)
    /// What was held before the first operation.
    case opening(Uuid)
    /// The savings plan, new or not.
    case plan(Uuid)
    /// The installments that wait.
    case installments(Uuid)

    var holdingId: Uuid {
        switch self {
        case .operation(let id, _), .opening(let id), .plan(let id), .installments(let id): id
        }
    }

    /// Whether what the sheet is about is still there: a sync can take the
    /// investment or the operation away under it.
    func stands(in holdings: [HoldingView]) -> Bool {
        guard let holding = holdings.first(where: { $0.id == holdingId }), !holding.archived else { return false }
        guard case .operation(_, let operationId?) = self else { return true }
        return holding.operations.contains { $0.id == operationId }
    }
}
