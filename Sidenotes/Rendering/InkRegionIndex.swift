import Foundation
import CoreGraphics

/// Repère fixe, indépendamment des bounds du dessin (même si elles
/// grandissent ou deviennent négatives). Toute empreinte est conservatrice.
struct InkRegionIndex: Sendable {
    let scale: CGFloat
    static let tilePixels = 512
    static let maxTiles = 40
    private(set) var members: [RenderTile: [Int]] = [:]
    private(set) var count = 0
    private let tileLimit: Int
    private let referenceLimit: Int
    private var references = 0

    // L'index de géométrie d'une page n'est pas son budget de textures.
    // Les caches raster historiques gardent leur limite de 40 tuiles ;
    // le GPU régional peut indexer davantage sans les allouer.
    init?(scale: CGFloat, tileLimit: Int = Self.maxTiles, referenceLimit: Int = Int.max) {
        guard scale.isFinite, scale >= 0.125, scale <= 8,
              (1...4096).contains(tileLimit), referenceLimit > 0 else { return nil }
        self.scale = scale
        self.tileLimit = tileLimit
        self.referenceLimit = referenceLimit
    }

    var edge: CGFloat { CGFloat(Self.tilePixels) / scale }

    func rect(for tile: RenderTile) -> CGRect {
        CGRect(x: CGFloat(tile.x) * edge, y: CGFloat(tile.y) * edge, width: edge, height: edge)
    }

    func coverage(_ bounds: CGRect) -> Set<RenderTile>? {
        if bounds.isNull || bounds.isEmpty { return [] }
        let r = bounds.insetBy(dx: -4, dy: -4)
        let values = [floor(r.minX / edge), floor(r.minY / edge),
                      ceil(r.maxX / edge) - 1, ceil(r.maxY / edge) - 1]
        guard values.allSatisfy({ $0.isFinite && abs($0) <= 100_000 }) else { return nil }
        let x0 = Int(values[0]), y0 = Int(values[1]), x1 = Int(values[2]), y1 = Int(values[3])
        guard x1 >= x0, y1 >= y0, x1 - x0 < tileLimit, y1 - y0 < tileLimit,
              (x1 - x0 + 1) * (y1 - y0 + 1) <= tileLimit else { return nil }
        var result: Set<RenderTile> = []
        for y in y0...y1 { for x in x0...x1 { result.insert(.init(x: x, y: y)) } }
        return result
    }

    /// En cas de dépassement, ne pas muter l'index existant.
    mutating func append(_ bounds: [CGRect]) -> Set<RenderTile>? {
        var next = members
        var dirty: Set<RenderTile> = []
        var nextReferences = references
        for (offset, bound) in bounds.enumerated() {
            guard let keys = coverage(bound), keys.count <= referenceLimit - nextReferences else { return nil }
            nextReferences += keys.count
            for key in keys { next[key, default: []].append(count + offset) }
            dirty.formUnion(keys)
            guard next.count <= tileLimit else { return nil }
        }
        members = next
        references = nextReferences
        count += bounds.count
        return dirty
    }
}
