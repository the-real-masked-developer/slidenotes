import Foundation

/// Historique borné : le mode différentiel retient des opérations inverses,
/// pas des snapshots complets. Le mode générique historique reste disponible.
struct UndoHistory<State> {
    struct Step {
        let undo: (inout State) -> Void
        let redo: (inout State) -> Void
    }

    private var past: [Step] = []
    private var future: [Step] = []
    private let limit: Int
    private let makeStep: (State, State) -> Step
    private(set) var current: State

    init(initial: State, limit: Int = 100, makeStep: ((State, State) -> Step)? = nil) {
        self.current = initial
        self.limit = max(0, limit)
        self.makeStep = makeStep ?? { before, after in
            Step(undo: { $0 = before }, redo: { $0 = after })
        }
    }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var undoCount: Int { past.count }

    mutating func reset(to state: State) {
        past.removeAll(keepingCapacity: true)
        future.removeAll(keepingCapacity: true)
        current = state
    }

    mutating func record(_ state: State) {
        if limit > 0 {
            past.append(makeStep(current, state))
            if past.count > limit { past.removeFirst(past.count - limit) }
        }
        future.removeAll(keepingCapacity: true)
        current = state
    }

    mutating func undo() -> State? {
        guard let step = past.popLast() else { return nil }
        step.undo(&current)
        future.append(step)
        return current
    }

    mutating func redo() -> State? {
        guard let step = future.popLast() else { return nil }
        step.redo(&current)
        past.append(step)
        return current
    }
}
