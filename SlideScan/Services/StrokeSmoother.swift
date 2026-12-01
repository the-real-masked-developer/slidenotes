import PencilKit

/// Lissage du trait après le tracé (stabilisation) et « lignes droites » du surligneur.
/// On ne déplace que la position des points : épaisseur, pression et inclinaison restent celles du geste.
enum StrokeSmoother {
    /// `amount` : 0 = trait brut, 1 = très lissé.
    static func smooth(_ stroke: PKStroke, amount: Double) -> PKStroke {
        guard amount > 0.02 else { return stroke }
        let pts = Array(stroke.path)
        guard pts.count > 4 else { return stroke }
        let radius = max(1, Int((amount * 7).rounded()))
        let passes = amount > 0.66 ? 2 : 1
        var locs = pts.map(\.location)
        for _ in 0..<passes {
            var out = locs
            for i in 1..<(locs.count - 1) {
                // Fenêtre triangulaire qui se resserre aux extrémités : début et fin du trait restent en place.
                let r = min(radius, i, locs.count - 1 - i)
                var sx: CGFloat = 0, sy: CGFloat = 0, sw: CGFloat = 0
                for k in -r...r {
                    let w = CGFloat(r + 1 - abs(k))
                    sx += locs[i + k].x * w; sy += locs[i + k].y * w; sw += w
                }
                out[i] = CGPoint(x: sx / sw, y: sy / sw)
            }
            locs = out
        }
        let points = zip(pts, locs).map { p, l in
            PKStrokePoint(location: l, timeOffset: p.timeOffset, size: p.size, opacity: p.opacity,
                          force: p.force, azimuth: p.azimuth, altitude: p.altitude)
        }
        var s = stroke
        s.path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
        return s
    }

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
