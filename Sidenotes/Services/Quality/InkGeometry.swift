import Foundation
import CoreGraphics

// MARK: - Calculs purs testés à chaque compilation (tests/QualityChecks)

/// Échelle logarithmique des épaisseurs : autant de précision entre 0,1 et 1 qu'entre 10 et 100.
enum WidthScale {
    static func position(of v: CGFloat, in r: ClosedRange<CGFloat>) -> CGFloat {
        let lo: CGFloat = max(r.lowerBound, 0.01)
        let hi: CGFloat = max(r.upperBound, lo * 1.01)
        let t: CGFloat = log(max(v, lo) / lo) / log(hi / lo)
        return min(max(t, 0), 1)
    }
    static func value(at t: CGFloat, in r: ClosedRange<CGFloat>) -> CGFloat {
        let lo: CGFloat = max(r.lowerBound, 0.01)
        let hi: CGFloat = max(r.upperBound, lo * 1.01)
        let v: CGFloat = lo * pow(hi / lo, min(max(t, 0), 1))
        if v < 1 { return (v * 20).rounded() / 20 }
        if v < 10 { return (v * 10).rounded() / 10 }
        return v.rounded()
    }
}

/// Lissage du moteur d'écriture : moyenne gaussienne centrée, fenêtre resserrée aux extrémités.
enum InkMath {
    static func kernel(sigma: CGFloat) -> [CGFloat] {
        guard sigma >= 0.35 else { return [1] }
        let r = Int((sigma * 2.5).rounded(.up))
        let twoSigma2: CGFloat = 2 * sigma * sigma
        var out: [CGFloat] = []
        for k in 0...r {
            let d = CGFloat(k * k)
            out.append(exp(-d / twoSigma2))
        }
        return out
    }

    /// Point i lissé parmi n points (`point(j)` donne le point j, pour j ≥ minIndex).
    /// Début et pointe ne bougent pas ; un point à plus de `kernel.count - 1` pas de la fin ne change plus
    /// quand le trait s'allonge (c'est ce qui permet de figer le trait déjà écrit).
    static func smoothed(_ i: Int, count n: Int, kernel: [CGFloat], minIndex: Int = 0,
                         point: (Int) -> CGPoint) -> CGPoint {
        let radius = kernel.count - 1
        let rr = min(radius, i, n - 1 - i, i - minIndex)
        if rr <= 0 { return point(i) }
        var x: CGFloat = 0, y: CGFloat = 0, sum: CGFloat = 0
        for k in -rr...rr {
            let w = kernel[abs(k)], q = point(i + k)
            x += q.x * w; y += q.y * w; sum += w
        }
        return CGPoint(x: x / sum, y: y / sum)
    }
}

/// « Gribouiller pour effacer » : un vrai va-et-vient serré (≥ 3 allers-retours qui balaient presque toute la zone).
/// L'écriture, même liée ou rapide, avance : elle n'en fait jamais autant sur toute sa largeur.
enum ScribbleShape {
    static func isZigzag(_ pts: [CGPoint]) -> Bool {
        guard pts.count >= 16 else { return false }
        let xs: [CGFloat] = pts.map { $0.x }
        let ys: [CGFloat] = pts.map { $0.y }
        let w: CGFloat = (xs.max() ?? 0) - (xs.min() ?? 0)
        let h: CGFloat = (ys.max() ?? 0) - (ys.min() ?? 0)
        let along = w >= h
        let span = max(w, h), cross = min(w, h)
        guard span > 6 else { return false }
        let values = along ? xs : ys
        var sweeps: [CGFloat] = []
        var start = values[0], extreme = values[0]
        var direction: CGFloat = 0
        for v in values.dropFirst() {
            if direction == 0 {
                if abs(v - start) > span * 0.25 { direction = v > start ? 1 : -1; extreme = v }
            } else if (v - extreme) * direction > 0 {
                extreme = v
            } else if abs(v - extreme) > span * 0.25 {
                sweeps.append(abs(extreme - start))
                start = extreme; extreme = v; direction = -direction
            }
        }
        if direction != 0 { sweeps.append(abs(extreme - start)) }
        let full = sweeps.filter { $0 >= span * 0.55 }.count
        var length: CGFloat = 0
        for (a, c) in zip(pts, pts.dropFirst()) { length += hypot(c.x - a.x, c.y - a.y) }
        // Trois allers-retours francs suffisent ; garder les garde-fous contre l’écriture normale.
        return full >= 6 && length > span * 5 && cross <= span * 0.9
    }
}


/// Intersections géométriques pour le lasso, indépendantes du moteur de tracé.
enum InkHitGeometry {
    static func pointSegmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, len2 = dx * dx + dy * dy
        if len2 <= 0.0000001 { return GPenTMath.distance(p, a) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1)
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    static func contains(_ p: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if pointSegmentDistance(p, a, b) < 0.0001 { return true }
            if (a.y > p.y) != (b.y > p.y) {
                let x = a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y)
                if p.x < x { inside.toggle() }
            }
        }
        return inside
    }

    static func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
        let ux = b.x - a.x, uy = b.y - a.y, vx = d.x - c.x, vy = d.y - c.y
        let den = ux * vy - uy * vx
        if abs(den) > 0.0000001 {
            let wx = c.x - a.x, wy = c.y - a.y
            let t = (wx * vy - wy * vx) / den, s = (wx * uy - wy * ux) / den
            if (0...1).contains(t) && (0...1).contains(s) { return 0 }
        }
        return min(min(pointSegmentDistance(a, c, d), pointSegmentDistance(b, c, d)),
                   min(pointSegmentDistance(c, a, b), pointSegmentDistance(d, a, b)))
    }

    /// Même une extrémité de trait, une traversée sans sommet intérieur, ou l'épaisseur
    /// seule peuvent toucher le lasso. La boîte seule ne suffit jamais à sélectionner.
    static func touches(_ points: [CGPoint], radii: [CGFloat], polygon: [CGPoint]) -> Bool {
        guard !points.isEmpty, radii.count == points.count, polygon.count >= 3 else { return false }
        let edges = polygon.indices.map { (polygon[$0], polygon[($0 + 1) % polygon.count]) }
        if points.contains(where: { contains($0, polygon: polygon) }) { return true }
        for i in points.indices {
            let a = points[i], b = points[min(i + 1, points.count - 1)]
            let r = max(radii[i], radii[min(i + 1, radii.count - 1)], 0)
            for (c, d) in edges where segmentDistance(a, b, c, d) <= r + 0.0001 { return true }
        }
        return false
    }

    static func polygonsOverlap(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        guard a.count >= 3, b.count >= 3 else { return false }
        if a.contains(where: { contains($0, polygon: b) }) || b.contains(where: { contains($0, polygon: a) }) { return true }
        return touches(a + [a[0]], radii: Array(repeating: 0, count: a.count + 1), polygon: b)
    }

    static func rectangle(_ rect: CGRect, rotation: CGFloat = 0) -> [CGPoint] {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        let cs = cos(rotation), sn = sin(rotation)
        return corners.map { p in
            let x = p.x - c.x, y = p.y - c.y
            return CGPoint(x: c.x + x * cs - y * sn, y: c.y + x * sn + y * cs)
        }
    }
}




/// Réponse monotone C1 de la pression : cinq points, bornes fixes, interpolation cubique de Hermite.
struct PressureCurve: Equatable, Sendable {
    static let defaultKey = "ink.defaultCurve"
    static let linear = PressureCurve([0, 0.25, 0.5, 0.75, 1])
    static let soft = PressureCurve([0, 0.48, 0.72, 0.9, 1])
    static let firm = PressureCurve([0, 0.10, 0.28, 0.55, 1])
    private(set) var values: [Double]
    private var slopes: [Double]
    init(_ values: [Double]?) {
        guard let values, values.count == 5, values.allSatisfy({ $0.isFinite }),
              values.first == 0, values.last == 1,
              zip(values, values.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) else {
            let v: [Double] = [0, 0.25, 0.5, 0.75, 1]
            self.values = v; self.slopes = Self.tangents(v); return
        }
        self.values = values
        self.slopes = Self.tangents(values)
    }
    private static func tangents(_ v: [Double]) -> [Double] {
        let d = (0..<4).map { v[$0+1] - v[$0] }
        // Moyenne harmonique des sécantes ; nulle aux plateaux.
        let mid = (1...3).map { i -> Double in
            let a = d[i-1], b = d[i]
            return a > 0 && b > 0 ? 2*a*b/(a+b) : 0
        }
        return [d[0]] + mid + [d[3]]
    }
    /// Contrôles Y exacts du Bézier commun au graphe et au moteur.
    func segment(_ i: Int) -> (start: Double, control1: Double, control2: Double, end: Double) {
        (values[i], values[i] + slopes[i]/3, values[i+1] - slopes[i+1]/3, values[i+1])
    }
    init(encoded: String) { self.init(encoded.split(separator: ",").compactMap { Double($0) }) }
    var encoded: String { values.map { String($0) }.joined(separator: ",") }
    static var storedDefault: PressureCurve {
        PressureCurve(encoded: UserDefaults.standard.string(forKey: defaultKey) ?? "")
    }
    mutating func move(_ index: Int, to value: Double) {
        guard (1...3).contains(index), value.isFinite else { return }
        values[index] = min(values[index + 1], max(values[index - 1], value))
        slopes = Self.tangents(values)
    }
    func response(_ force: CGFloat) -> CGFloat {
        guard force.isFinite else { return 0.5 }
        let clamped = min(1, max(0, force))
        if values[1] == 0.25 && values[2] == 0.5 && values[3] == 0.75 { return clamped }
        let x = Double(clamped) * 4
        let i = min(Int(x), 3)
        let t = x - Double(i), u = 1 - t, s = segment(i)
        let y = u*u*u*s.start + 3*u*u*t*s.control1 + 3*u*t*t*s.control2 + t*t*t*s.end
        return CGFloat(min(s.end, max(s.start, y)))
    }
}

