import Foundation
import CoreGraphics

/// Remonter les parents par UUID en tolérant les cycles ou un parent absent.
enum FolderHierarchy {
    /// Refuse le déplacement vers soi-même, un descendant ou une chaîne déjà cyclique.
    static func canMove(_ id: UUID, to target: UUID?, parent: (UUID) -> UUID?) -> Bool {
        var current = target
        var visited: Set<UUID> = [id]
        while let node = current {
            guard visited.insert(node).inserted else { return false }
            current = parent(node)
        }
        return true
    }

    static func hasAncestor(_ start: UUID?, parent: (UUID) -> UUID?, matches: (UUID) -> Bool) -> Bool {
        var current = start
        var visited = Set<UUID>()
        while let id = current, visited.insert(id).inserted {
            if matches(id) { return true }
            current = parent(id)
        }
        return false
    }
}
