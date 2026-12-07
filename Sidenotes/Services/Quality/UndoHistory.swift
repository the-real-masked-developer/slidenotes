import Foundation

/// Historique borné indépendant du type d'état et de toute interface.
struct UndoHistory<State> {
    private var past: [State] = []
    private var future: [State] = []
    private let limit: Int
    private(set) var current: State

    init(initial: State, limit: Int = 100) {
        self.current = initial
        self.limit = max(0, limit)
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
        past.append(current)
        if past.count > limit { past.removeFirst(past.count - limit) }
        future.removeAll(keepingCapacity: true)
        current = state
    }

    mutating func undo() -> State? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        current = previous
        return previous
    }

    mutating func redo() -> State? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        current = next
        return next
    }
}
