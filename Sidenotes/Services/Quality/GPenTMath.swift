import Foundation
import CoreGraphics

// MARK: - GPen T : géométrie indépendante, sans UIKit ni PencilKit.

enum GPenTMath {
    enum Nib { case ball, fountain, brush, marker }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(b.x - a.x, b.y - a.y)
    }

    /// Stabilisation locale, non récursive : une seule mesure réelle future suffit.
    /// La pointe et le début restent bruts ; un point intérieur n'est jamais déplacé
    /// de plus de 1,8 point écran. Les angles marqués sont protégés.
    static func center(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                       amount: CGFloat, zoom: CGFloat) -> CGPoint {
        let s = min(max(amount, 0), 1)
        guard s > 0 else { return b }
        let z = max(zoom, 0.01)
        let u = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let v = CGPoint(x: c.x - b.x, y: c.y - b.y)
        let d1 = hypot(u.x, u.y), d2 = hypot(v.x, v.y)
        guard d1 > 0.0001, d2 > 0.0001 else { return b }
        let cosine = min(1, max(-1, (u.x * v.x + u.y * v.y) / (d1 * d2)))
        let corner: CGFloat = min(d1, d2) * z > 1.5
            ? min(max((cosine - 0.20) / 0.65, 0), 1) : 1
        let ratio = d1 / (d1 + d2)
        let chord = CGPoint(x: a.x + (c.x - a.x) * ratio, y: a.y + (c.y - a.y) * ratio)
        let dx = chord.x - b.x, dy = chord.y - b.y
        let error = hypot(dx, dy)
        guard error > 0 else { return b }
        let w = min(0.82 * s * corner, (1.8 * s / z) / error)
        return CGPoint(x: b.x + dx * w, y: b.y + dy * w)
    }

    /// Fenêtre à cinq points : élargit le lissage sur les portions régulières,
    /// sans dépasser le déplacement maximal du filtre local ni traverser un angle.
    /// Les points voisins sont toujours les mesures brutes, jamais les sorties filtrées.
    static func smoothCenter(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                             outerLeft: CGPoint?, outerRight: CGPoint?,
                             amount: CGFloat, zoom: CGFloat) -> CGPoint {
        let local = center(a, b, c, amount: amount, zoom: zoom)
        guard amount > 0, let left = outerLeft, let right = outerRight else { return local }
        func cosine(_ x: CGPoint, _ y: CGPoint, _ z: CGPoint) -> CGFloat {
            let ux = y.x - x.x, uy = y.y - x.y
            let vx = z.x - y.x, vy = z.y - y.y
            let d = hypot(ux, uy) * hypot(vx, vy)
            return d > 0.000001 ? min(1, max(-1, (ux * vx + uy * vy) / d)) : -1
        }
        let continuity = min(cosine(left, a, b), min(cosine(a, b, c), cosine(b, c, right)))
        let mix = 0.40 * min(max((continuity - 0.5) / 0.5, 0), 1)
        guard mix > 0 else { return local }
        let wide = center(left, b, right, amount: amount, zoom: zoom)
        // Combinaison convexe de deux positions bornées : déplacement total également borné.
        return CGPoint(x: local.x + (wide.x - local.x) * mix,
                       y: local.y + (wide.y - local.y) * mix)
    }

    /// Filtre temporel : même réponse à un appui constant à 60, 120 ou 240 Hz.
    /// La durée est en secondes ; les timestamps identiques ne comptent pas deux fois.
    static func temporalBlend(previous: CGFloat, target: CGFloat,
                              elapsed: TimeInterval, timeConstant: TimeInterval) -> CGFloat {
        guard elapsed > 0 else { return previous }
        let alpha = CGFloat(1 - exp(-elapsed / max(timeConstant, 0.001)))
        return previous + (target - previous) * alpha
    }

    /// Inverse monotone d'une courbe de calibration optique. Les mesures
    /// invisibles, non finies et les plateaux ne peuvent pas créer de division
    /// par zéro. En dehors de la plage mesurée, ne pas extrapoler à l'aveugle.
    struct WidthCalibration {
        private let knots: [(size: CGFloat, optical: CGFloat)]
        init(samples: [(size: CGFloat, optical: CGFloat)]) {
            var accepted: [(size: CGFloat, optical: CGFloat)] = []
            for sample in samples.sorted(by: { $0.size < $1.size }) {
                guard sample.size.isFinite, sample.optical.isFinite,
                      sample.size > 0, sample.optical > 0.01 else { continue }
                if let last = accepted.last,
                   (sample.size <= last.size || sample.optical <= last.optical + 0.0001) { continue }
                accepted.append(sample)
            }
            knots = accepted
        }
        var isUsable: Bool { knots.count >= 2 }
        func size(for width: CGFloat) -> CGFloat? {
            guard isUsable, width.isFinite, let first = knots.first, let last = knots.last else { return nil }
            if width <= first.optical { return first.size }
            if width >= last.optical { return last.size }
            for (a, b) in zip(knots, knots.dropFirst()) where width <= b.optical {
                let t = (width - a.optical) / (b.optical - a.optical)
                return a.size + (b.size - a.size) * t
            }
            return last.size
        }
    }

    /// Taille optique en points de page. Le marqueur conserve sa plage indépendante.
    static let minimumPenWidth: CGFloat = 0.6

    /// Évite le gros disque d'attaque pour les grandes plumes. La progression
    /// dépend de la distance parcourue, pas de la vitesse ou de la fréquence.
    static func fountainAttack(width: CGFloat, nominal: CGFloat, distance: CGFloat) -> CGFloat {
        guard nominal > 5.9 else { return width }
        let t = min(max(distance / max(nominal * 0.8, 1), 0), 1)
        let smooth = t * t * (3 - 2 * t)
        let strength = min((nominal - 5.9) / 2, 1)
        let cap = nominal * (1 - 0.65 * strength * (1 - smooth))
        return min(width, max(minimumPenWidth, cap))
    }

    /// Jonction de plume : ne pas utiliser la seule direction de la corde
    /// au sommet d'un angle aigu. Les deux branches donnent une borne locale.
    /// Les courbes à rotation progressive, les segments et les mines fines
    /// restent inchangés. Fenêtre bornée (deux points de chaque côté).
    static func fountainJoinWidth(width: CGFloat, nominal: CGFloat, pressure: CGFloat,
                                  a: CGPoint, b: CGPoint, c: CGPoint,
                                  outerLeft: CGPoint?, outerRight: CGPoint?,
                                  azimuth: CGFloat?, altitude: CGFloat?,
                                  pressureEnabled: Bool, tiltEnabled: Bool) -> CGFloat {
        guard nominal > 1.5 else { return width }
        let u = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let v = CGPoint(x: c.x - b.x, y: c.y - b.y)
        let du = hypot(u.x, u.y), dv = hypot(v.x, v.y)
        guard du > 0.0001, dv > 0.0001 else { return width }
        func cosine(_ x: CGPoint, _ y: CGPoint) -> CGFloat {
            let d = hypot(x.x, x.y) * hypot(y.x, y.y)
            return d > 0.000001 ? min(1, max(-1, (x.x * y.x + x.y * y.y) / d)) : 1
        }
        let central = cosine(u, v)
        guard central < 0.25 else { return width }
        // Un angle local se distingue d'un arc grossièrement échantillonné
        // par la direction plus stable sur les branches voisines.
        var neighbor = CGFloat(1)
        if let left = outerLeft {
            neighbor = min(neighbor, cosine(CGPoint(x: a.x - left.x, y: a.y - left.y), u))
        }
        if let right = outerRight {
            neighbor = min(neighbor, cosine(v, CGPoint(x: right.x - c.x, y: right.y - c.y)))
        }
        let wide = min(max((nominal - 14) / 26, 0), 1)
        let sharpness = min(max((0.25 - central) / 0.9 * (1 + 1.15 * wide), 0), 1)
        let locality = min(max((neighbor - central) / 0.55, 0), 1)
        let scale = min(max((nominal - 1.5) / 2, 0), 1)
        let strength = sharpness * locality * scale
        guard strength > 0 else { return width }
        let incoming = Self.width(.fountain, nominal: nominal, pressure: pressure,
                                  direction: atan2(u.y, u.x), azimuth: azimuth, altitude: altitude,
                                  pressureEnabled: pressureEnabled, tiltEnabled: tiltEnabled)
        let outgoing = Self.width(.fountain, nominal: nominal, pressure: pressure,
                                  direction: atan2(v.y, v.x), azimuth: azimuth, altitude: altitude,
                                  pressureEnabled: pressureEnabled, tiltEnabled: tiltEnabled)
        let cap = max(minimumPenWidth, min(incoming, outgoing) * (1 - (0.25 + 0.30 * wide) * strength))
        return width - max(0, width - cap) * strength
    }

    /// Grande plume : le disque au sommet d'un angle s'étend sur les points voisins.
    /// Plafonner aussi deux échantillons de chaque côté, avec un fondu spatial.
    /// Fenêtre bornée, pas de révision des points déjà figés ; sous 14 pt, comportement historique.
    static func fountainWideJoinWidth(width: CGFloat, nominal: CGFloat, pressure: CGFloat,
                                      index: Int, count: Int, point: (Int) -> CGPoint, arc: (Int) -> CGFloat,
                                      azimuth: CGFloat?, altitude: CGFloat?,
                                      pressureEnabled: Bool, tiltEnabled: Bool) -> CGFloat {
        guard count >= 3, index >= 0, index < count else { return width }
        let wide = min(max((nominal - 14) / 26, 0), 1)
        let radius = max(nominal * 0.45, 1)
        let reach = wide > 0 ? 2 : 0
        let lo = max(1, index - reach), hi = min(count - 2, index + reach)
        guard lo <= hi else { return width }
        var result = width
        for j in lo...hi {
            let atCorner = fountainJoinWidth(width: width, nominal: nominal, pressure: pressure,
                a: point(j-1), b: point(j), c: point(j+1),
                outerLeft: j >= 2 ? point(j-2) : nil, outerRight: j+2 < count ? point(j+2) : nil,
                azimuth: azimuth, altitude: altitude, pressureEnabled: pressureEnabled, tiltEnabled: tiltEnabled)
            if j == index {
                result = min(result, atCorner)
            } else {
                let t = min(max(1 - abs(arc(j) - arc(index)) / radius, 0), 1)
                let blend = t * t * (3 - 2 * t) * 0.85 * wide
                result = min(result, width - (width - atCorner) * blend)
            }
        }
        return max(minimumPenWidth, result)
    }

    /// Diamètre de la mine en points écran ; aucune limite arbitraire pour
    /// les grandes mines. Le marqueur de position des très petites mines
    /// est un élément UI distinct de cette mesure.
    /// Estimation de l'attaque GPen T, calculée comme le premier point.
    /// La force avant contact est inconnue : estimation faible, pas une mesure.
    static func hoverWidth(_ nib: Nib, nominal: CGFloat, azimuth: CGFloat?, altitude: CGFloat?,
                           pressureEnabled: Bool, tiltEnabled: Bool) -> CGFloat {
        let w = width(nib, nominal: nominal, pressure: 0.1, direction: 0,
                      azimuth: azimuth, altitude: altitude,
                      pressureEnabled: pressureEnabled, tiltEnabled: tiltEnabled)
        return nib == .fountain ? fountainAttack(width: w, nominal: nominal, distance: 0) : w
    }

    static func hoverDiameter(width: CGFloat, zoom: CGFloat) -> CGFloat? {
        guard width.isFinite, zoom.isFinite, width > 0, zoom > 0 else { return nil }
        let diameter = width * zoom
        return diameter.isFinite ? diameter : nil
    }

    static func nominalRange(_ nib: Nib) -> ClosedRange<CGFloat> {
        switch nib {
        case .ball, .fountain, .brush: return minimumPenWidth...300
        case .marker: return 1...80
        }
    }

    /// Migration 5 → 4 : conserver le minimum, le maximum et la mine active.
    /// Même suppression pour toutes les pointes, dont l'index actif est partagé.
    static func removedPresetIndex(active: Int) -> Int { active == 1 ? 3 : 1 }

    static func fourPresets(_ widths: [CGFloat], removing index: Int) -> [CGFloat] {
        guard widths.count == 5, widths.indices.contains(index) else { return widths }
        var result = widths
        result.remove(at: index)
        return result
    }

    static func contactPressure(_ reported: CGFloat, previous: CGFloat, lifting: Bool) -> CGFloat {
        min(max(lifting ? previous : reported, 0), 1)
    }

    /// Épaisseur optique relative à la mine sélectionnée ; sans dépendance au zoom.
    static func width(_ nib: Nib, nominal: CGFloat, pressure: CGFloat,
                      direction: CGFloat, azimuth: CGFloat?, altitude: CGFloat?,
                      pressureEnabled: Bool, tiltEnabled: Bool) -> CGFloat {
        let f = pressureEnabled ? min(max(pressure, 0), 1) : 0.5
        let factor: CGFloat
        switch nib {
        case .ball:
            factor = 1
        case .fountain:
            let axis = tiltEnabled ? (azimuth.map { $0 + .pi / 2 } ?? -.pi / 4) : -.pi / 4
            let broad = abs(sin(direction - axis))
            factor = (0.30 + 0.70 * broad) * (0.85 + 0.30 * f)
        case .brush:
            let tilt: CGFloat = tiltEnabled ? (altitude.map { 1 + 0.30 * max(0, cos($0)) } ?? 1) : 1
            factor = (0.38 + 0.62 * pow(f / 0.5, 0.8)) * tilt
        case .marker:
            factor = 1
        }
        let range = nominalRange(nib)
        let base = min(max(nominal, range.lowerBound), range.upperBound)
        return min(max(range.lowerBound, base * factor), range.upperBound)
    }

    static func bounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var x0 = first.x, x1 = first.x, y0 = first.y, y1 = first.y
        for p in points.dropFirst() {
            x0 = min(x0, p.x); x1 = max(x1, p.x)
            y0 = min(y0, p.y); y1 = max(y1, p.y)
        }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    struct Shape {
        var points: [CGPoint]
        var anchor: CGPoint
    }

    /// La reconnaissance n'est appelée qu'après maintien. Elle rejette les boucles
    /// irrégulières plutôt que de transformer automatiquement chaque boucle en cercle.
    static func snap(_ points: [CGPoint], zoom: CGFloat) -> Shape? {
        guard points.count >= 4, let first = points.first, let last = points.last else { return nil }
        let length = zip(points, points.dropFirst()).reduce(CGFloat.zero) { $0 + distance($1.0, $1.1) }
        guard length * max(zoom, 0.01) >= 20 else { return nil }
        let chord = distance(first, last)
        if chord >= length * 0.92 {
            return Shape(points: [first, last], anchor: first)
        }
        guard chord <= length * 0.20 else { return nil }
        let box = bounds(points)
        guard min(box.width, box.height) * zoom >= 8 else { return nil }
        let center = CGPoint(x: box.midX, y: box.midY)
        let rx = box.width / 2, ry = box.height / 2
        let error = points.reduce(CGFloat.zero) { sum, p in
            let r = hypot((p.x - center.x) / rx, (p.y - center.y) / ry)
            return sum + (r - 1) * (r - 1)
        }
        let rms = sqrt(error / CGFloat(points.count))
        let perimeter = 2 * CGFloat.pi * sqrt((rx * rx + ry * ry) / 2)
        if rms < 0.13, (0.72...1.35).contains(length / perimeter) {
            let circular = (0.80...1.25).contains(rx / ry)
            let a = circular ? (rx + ry) / 2 : rx, b = circular ? (rx + ry) / 2 : ry
            let n = min(256, max(48, Int(perimeter * zoom / 2)))
            let outline = (0...n).map { i -> CGPoint in
                let t = 2 * CGFloat.pi * CGFloat(i) / CGFloat(n)
                return CGPoint(x: center.x + a * cos(t), y: center.y + b * sin(t))
            }
            return Shape(points: outline, anchor: center)
        }
        // Polygones simples : simplification à l'échelle de la forme, puis contrôle
        // du nombre de sommets, de la convexité et de la longueur.
        let diagonal = hypot(box.width, box.height)
        let epsilon = diagonal * 0.065
        // Fermer explicitement, même si le dernier point est légèrement éloigné.
        var open = points
        if chord < diagonal * 0.035 { open.removeLast() }
        guard let start = open.indices.max(by: { distance(open[$0], center) < distance(open[$1], center) }) else { return nil }
        let ring = Array(open[start...]) + Array(open[..<start]) + [open[start]]
        // Un coin arrondi ou tremblé peut donner cinq sommets au seuil initial.
        // Essayer une simplification graduelle, tout en vérifiant le résidu ensuite.
        var vertices = simplify(ring, epsilon: epsilon)
        if vertices.count > 5 { vertices = simplify(ring, epsilon: diagonal * 0.095) }
        if vertices.count > 1 { vertices.removeLast() }
        var changed = true
        while changed && vertices.count > 3 {
            changed = false
            for i in vertices.indices {
                let a = vertices[(i + vertices.count - 1) % vertices.count]
                let b = vertices[i], c = vertices[(i + 1) % vertices.count]
                if InkHitGeometry.pointSegmentDistance(b, a, c) < epsilon * 0.6 {
                    vertices.remove(at: i); changed = true; break
                }
            }
        }
        guard (3...4).contains(vertices.count) else { return nil }
        let signs = vertices.indices.map { i -> CGFloat in
            let a = vertices[i], b = vertices[(i + 1) % vertices.count], c = vertices[(i + 2) % vertices.count]
            return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
        }
        guard signs.allSatisfy({ $0 > 0 }) || signs.allSatisfy({ $0 < 0 }) else { return nil }
        let closed = vertices + [vertices[0]]
        let polygonLength = zip(closed, closed.dropFirst()).reduce(CGFloat.zero) { $0 + distance($1.0, $1.1) }
        guard (0.75...1.25).contains(polygonLength / length) else { return nil }
        let residual = points.reduce(CGFloat.zero) { sum, p in
            let d = zip(closed, closed.dropFirst()).map { InkHitGeometry.pointSegmentDistance(p, $0.0, $0.1) }.min() ?? diagonal
            return sum + d * d
        }
        guard sqrt(residual / CGFloat(points.count)) <= diagonal * 0.075 else { return nil }
        // Quatre côtés presque orthogonaux : reconstruire un vrai rectangle,
        // carré si les longueurs sont proches, en respectant son orientation.
        if vertices.count == 4, let fitted = regularRectangle(vertices) { vertices = fitted }
        vertices.append(vertices[0])
        return Shape(points: vertices, anchor: center)
    }

    private static func regularRectangle(_ v: [CGPoint]) -> [CGPoint]? {
        let edges = v.indices.map { i in CGPoint(x: v[(i + 1) % 4].x - v[i].x,
                                                y: v[(i + 1) % 4].y - v[i].y) }
        for i in edges.indices {
            let a = edges[i], b = edges[(i + 1) % 4]
            let d = hypot(a.x, a.y) * hypot(b.x, b.y)
            guard d > 0.001, abs((a.x * b.x + a.y * b.y) / d) < 0.42 else { return nil }
        }
        let axis = CGPoint(x: edges[0].x - edges[2].x, y: edges[0].y - edges[2].y)
        let norm = hypot(axis.x, axis.y)
        guard norm > 0.001 else { return nil }
        let u = CGPoint(x: axis.x / norm, y: axis.y / norm)
        let w = CGPoint(x: -u.y, y: u.x)
        let c = CGPoint(x: v.map(\.x).reduce(0,+) / 4, y: v.map(\.y).reduce(0,+) / 4)
        var a = v.map { abs(($0.x-c.x)*u.x + ($0.y-c.y)*u.y) }.reduce(0,+) / 4
        var b = v.map { abs(($0.x-c.x)*w.x + ($0.y-c.y)*w.y) }.reduce(0,+) / 4
        guard min(a,b) > 0.001 else { return nil }
        if (0.84...1.19).contains(a/b) { let side = (a+b)/2; a=side; b=side }
        return v.map { p in
            let sx: CGFloat = (p.x-c.x)*u.x+(p.y-c.y)*u.y >= 0 ? 1 : -1
            let sy: CGFloat = (p.x-c.x)*w.x+(p.y-c.y)*w.y >= 0 ? 1 : -1
            return CGPoint(x: c.x + sx*a*u.x + sy*b*w.x, y: c.y + sx*a*u.y + sy*b*w.y)
        }
    }

    private static func simplify(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2, let first = pts.first, let last = pts.last else { return pts }
        // Itératif : pas de récursion non bornée sur un tracé très long.
        var keep: Set<Int> = [0, pts.count - 1]
        var pending: [(Int, Int)] = [(0, pts.count - 1)]
        while let (lo, hi) = pending.popLast() {
            guard hi > lo + 1 else { continue }
            var farthest = lo, error: CGFloat = epsilon
            for i in (lo + 1)..<hi {
                let d = InkHitGeometry.pointSegmentDistance(pts[i], pts[lo], pts[hi])
                if d > error { error = d; farthest = i }
            }
            if farthest != lo {
                keep.insert(farthest)
                pending.append((lo, farthest)); pending.append((farthest, hi))
            }
        }
        _ = first; _ = last
        return keep.sorted().map { pts[$0] }
    }
}

