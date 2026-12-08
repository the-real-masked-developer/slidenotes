import Foundation
import os

/// Budget global des surfaces réellement détenues, y compris les images que
/// SwiftUI peut encore retenir après éviction. Aucun polling ni timer.
final class MarkerSurfaceBudget: Sendable {
    static let shared = MarkerSurfaceBudget(limit: 64 * 1024 * 1024)
    private let limit: Int
    private let used = OSAllocatedUnfairLock(initialState: 0)

    init(limit: Int) { self.limit = max(0, limit) }
    var bytes: Int { used.withLock { $0 } }

    final class Lease: Sendable {
        private let owner: MarkerSurfaceBudget
        let bytes: Int
        fileprivate init(owner: MarkerSurfaceBudget, bytes: Int) {
            self.owner = owner
            self.bytes = bytes
        }
        deinit { owner.release(bytes) }
    }

    func acquire(_ bytes: Int) -> Lease? {
        guard bytes > 0, bytes <= limit else { return nil }
        let accepted = used.withLock { count in
            guard count <= limit - bytes else { return false }
            count += bytes
            return true
        }
        return accepted ? Lease(owner: self, bytes: bytes) : nil
    }

    private func release(_ bytes: Int) { used.withLock { $0 -= bytes } }
}

