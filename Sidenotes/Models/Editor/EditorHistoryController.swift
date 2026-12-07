import Observation

/// Une seule propriété observée : la révision change seulement lorsque
/// l'historique change. Les snapshots ne sont pas observés ni dupliqués.
@MainActor @Observable
final class EditorHistoryController<State> {
    @ObservationIgnored private var buffer: UndoHistory<State>
    private(set) var revision = 0

    init(initial: State, makeStep: ((State, State) -> UndoHistory<State>.Step)? = nil) {
        buffer = UndoHistory(initial: initial, makeStep: makeStep)
    }

    var current: State { buffer.current }
    var canUndo: Bool { _ = revision; return buffer.canUndo }
    var canRedo: Bool { _ = revision; return buffer.canRedo }

    func reset(to state: State) {
        buffer.reset(to: state)
        revision += 1
    }

    func record(_ state: State) {
        buffer.record(state)
        revision += 1
    }

    @discardableResult
    func recordIfChanged(matches: (State) -> Bool, snapshot: () -> State) -> Bool {
        guard !matches(buffer.current) else { return false }
        record(snapshot())
        return true
    }

    func undo() -> State? {
        guard let state = buffer.undo() else { return nil }
        revision += 1
        return state
    }

    func redo() -> State? {
        guard let state = buffer.redo() else { return nil }
        revision += 1
        return state
    }
}
