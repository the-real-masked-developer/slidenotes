import PencilKit

/// « Lignes droites » du surligneur (la stabilisation en direct est dans `Views/LiveInk.swift`).
enum StrokeSmoother {
    /// Remplace le trait par une ligne droite entre son début et sa fin (épaisseur moyenne du geste).
    static func straightened(_ stroke: PKStroke) -> PKStroke {
        let pts = Array(stroke.path)
        guard let a = pts.first, let b = pts.last, pts.count > 1 else { return stroke }
        let sizes = pts.map(\.size)
        let size = CGSize(width: sizes.map(\.width).reduce(0, +) / CGFloat(sizes.count),
                          height: sizes.map(\.height).reduce(0, +) / CGFloat(sizes.count))
        let n = 12
        let points = (0...n).map { i -> PKStrokePoint in
            let t = CGFloat(i) / CGFloat(n)
            let l = CGPoint(x: a.location.x + (b.location.x - a.location.x) * t,
                            y: a.location.y + (b.location.y - a.location.y) * t)
            return PKStrokePoint(location: l, timeOffset: a.timeOffset + (b.timeOffset - a.timeOffset) * Double(t),
                                 size: size, opacity: a.opacity, force: a.force, azimuth: a.azimuth, altitude: a.altitude)
        }
        var s = stroke
        s.path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
        return s
    }
}
