import Foundation
import os

/// Comptabilité des allocations réelles, y compris leases en vol, images
/// et buffers inactifs du pool. Abaisser un plafond ne révoque jamais une
/// allocation vivante : les admissions suivantes sont refusées.
final class MarkerSurfaceBudget: Sendable {
    static let shared = MarkerSurfaceBudget(limit: 64 * 1024 * 1024)
    static let drawables = MarkerSurfaceBudget(limit: 64 * 1024 * 1024)
    static let drawableCount = MarkerSurfaceBudget(limit: 32)
    static let inkRasters = MarkerSurfaceBudget(limit: 48 * 1024 * 1024)

    private struct State: Sendable {
        var limit: Int
        var used = 0
    }

    private let state: OSAllocatedUnfairLock<State>
    init(limit: Int) { state = OSAllocatedUnfairLock(initialState: State(limit: max(0, limit))) }
    var bytes: Int { state.withLock { $0.used } }
    var limit: Int { state.withLock { $0.limit } }

    func setLimit(_ bytes: Int) { state.withLock { $0.limit = max(0, bytes) } }

    final class Lease: Sendable {
        private let owner: MarkerSurfaceBudget
        let bytes: Int
        fileprivate init(owner: MarkerSurfaceBudget, bytes: Int) {
            self.owner = owner
            self.bytes = bytes
        }
        deinit { owner.release(bytes) }
    }

    func canAcquire(_ bytes: Int) -> Bool {
        guard bytes > 0 else { return false }
        return state.withLock { bytes <= $0.limit && $0.used <= $0.limit - bytes }
    }

    func acquire(_ bytes: Int) -> Lease? {
        guard bytes > 0 else { return nil }
        let accepted = state.withLock { value in
            guard bytes <= value.limit, value.used <= value.limit - bytes else { return false }
            value.used += bytes
            return true
        }
        return accepted ? Lease(owner: self, bytes: bytes) : nil
    }

    private func release(_ bytes: Int) { state.withLock { $0.used -= bytes } }
}
