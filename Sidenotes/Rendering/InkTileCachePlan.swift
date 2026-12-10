import Foundation

/// Plan exact du cache d'encre GPU. Les identifiants sont ceux de ressources
/// immuables, pas des hashes de géométrie ou de pixels. L'ordre des couches
/// reste celui du dessin canonique. Le caller change de scène au zoom.
struct InkTileCachePlan: Sendable {
    enum Action: Equatable, Sendable {
        case keep
        case append(from: Int)
        case rebuild
    }
    struct Change: Equatable, Sendable {
        let tile: RenderTile
        let action: Action
    }
    struct Delta: Equatable, Sendable {
        let changes: [Change]
        let removed: Set<RenderTile>
    }

    static let maxTiles = 40
    static let maxLayersPerTile = 1024
    static let maxReferences = 8192

    static func diff(previous: [RenderTile: [UUID]], next: [RenderTile: [UUID]],
                     sameScene: Bool) -> Delta? {
        guard next.count <= maxTiles else { return nil }
        var references = 0
        for (tile, layers) in next {
            guard (-100_000...100_000).contains(tile.x),
                  (-100_000...100_000).contains(tile.y),
                  !layers.isEmpty, layers.count <= maxLayersPerTile,
                  references <= maxReferences - layers.count else { return nil }
            references += layers.count
        }
        let changes = next.keys.sorted { ($0.y, $0.x) < ($1.y, $1.x) }.map { key in
            let action: Action
            if sameScene, let old = previous[key], let layers = next[key] {
                if old == layers { action = .keep }
                else if old.count < layers.count, layers.starts(with: old) {
                    action = .append(from: old.count)
                } else { action = .rebuild }
            } else { action = .rebuild }
            return Change(tile: key, action: action)
        }
        return Delta(changes: changes, removed: Set(previous.keys).subtracting(next.keys))
    }
}
