import Foundation
import CoreGraphics

/// Index immuable d'un layout de pages, reconstruit uniquement quand le layout change.
/// Les origines et les fins sont monotones sur l'axe de défilement.
struct PageLayoutIndex {
    private let starts: [CGFloat]
    private let ends: [CGFloat]

    init(origins: [CGPoint] = [], lengths: [CGFloat] = [], horizontal: Bool = false) {
        let pairs = zip(origins, lengths).map { point, length in
            let start = horizontal ? point.x : point.y
            return (start, start + length)
        }
        starts = pairs.map { $0.0 }
        ends = pairs.map { $0.1 }
    }

    private func firstTrue(_ count: Int, _ predicate: (Int) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if predicate(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    /// Même convention que l'ancien parcours inversé : le milieu de l'espace
    /// entre deux pages appartient à la page suivante.
    func page(at coordinate: CGFloat, gap: CGFloat) -> Int {
        guard !starts.isEmpty, !coordinate.isNaN else { return 0 }
        return max(0, firstTrue(starts.count) { starts[$0] - gap / 2 > coordinate } - 1)
    }

    /// Intervalle candidat conservateur, filtré ensuite par CGRect.intersects
    /// afin de préserver les pages décentrées et les limites exactes.
    func candidates(minimum: CGFloat, maximum: CGFloat) -> Range<Int> {
        guard minimum <= maximum else { return 0..<0 }
        let lo = firstTrue(ends.count) { ends[$0] >= minimum }
        let hi = firstTrue(starts.count) { starts[$0] > maximum }
        return lo..<max(lo, hi)
    }
}

/// Index UUID séparé du contenu des pages : les valeurs restent dans le stockage.
struct PageIDIndex {
    private let indices: [UUID: Int]
    init(_ ids: [UUID] = []) {
        indices = Dictionary(ids.enumerated().map { ($0.element, $0.offset) },
                             uniquingKeysWith: { first, _ in first })
    }
    subscript(_ id: UUID) -> Int? { indices[id] }
}

 /// Révisions de miniatures : un trait ne change que la page concernée.
struct PageThumbnailRevisions {
    private var epoch = 0
    private var revisions: [UUID: Int] = [:]

    func key(for id: UUID) -> String { "\(epoch)-\(revisions[id] ?? 0)" }

    mutating func invalidate(_ id: UUID) {
        revisions[id, default: 0] += 1
    }

    mutating func invalidateAll() {
        epoch += 1
        revisions.removeAll(keepingCapacity: true)
    }
}


extension PageLayoutIndex {
    static func viewportCenter(offset: CGPoint, viewport: CGSize, occludedTop: CGFloat, zoom: CGFloat) -> CGPoint {
        let top = min(max(occludedTop, 0), max(viewport.height, 0))
        let z = max(zoom, 0.01)
        return CGPoint(x: (offset.x + viewport.width / 2) / z,
                       y: (offset.y + (top + viewport.height) / 2) / z)
    }
}
