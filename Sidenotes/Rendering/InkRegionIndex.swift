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

    init?(scale: CGFloat) {
        guard scale.isFinite, scale >= 0.125, scale <= 8 else { return nil }
        self.scale = scale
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
        guard x1 >= x0, y1 >= y0, x1 - x0 < Self.maxTiles, y1 - y0 < Self.maxTiles,
              (x1 - x0 + 1) * (y1 - y0 + 1) <= Self.maxTiles else { return nil }
        var result: Set<RenderTile> = []
        for y in y0...y1 { for x in x0...x1 { result.insert(.init(x: x, y: y)) } }
        return result
    }

    /// En cas de dépassement, ne pas muter l'index existant.
    mutating func append(_ bounds: [CGRect]) -> Set<RenderTile>? {
        var next = members
        var dirty: Set<RenderTile> = []
        for (offset, bound) in bounds.enumerated() {
            guard let keys = coverage(bound) else { return nil }
            for key in keys { next[key, default: []].append(count + offset) }
            dirty.formUnion(keys)
            guard next.count <= Self.maxTiles else { return nil }
        }
        members = next
        count += bounds.count
        return dirty
    }
}
