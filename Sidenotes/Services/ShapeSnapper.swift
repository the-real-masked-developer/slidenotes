import PencilKit

/// « Trace et maintiens » : si le stylet reste immobile à la fin d'un tracé,
/// le trait devient une forme propre (ligne, triangle, rectangle, ellipse/cercle).
enum ShapeSnapper {
    /// `held` : le maintien a été mesuré pendant le geste (PencilKit n'enregistre pas de points quand le stylet
    /// ne bouge plus : le maintien ne se voit donc pas toujours dans l'horodatage du trait).
    static func snap(_ stroke: PKStroke, held externalHeld: Bool? = nil) -> PKStroke? {
        let raw = Array(stroke.path)
        guard raw.count > 3, let lastPoint = raw.last else { return nil }
        let end = lastPoint.timeOffset
        let tail = raw.filter { end - $0.timeOffset <= 0.5 }
        let held = externalHeld ?? (end > 0.6 && tail.count >= 3 && tail.allSatisfy {
            hypot($0.location.x - lastPoint.location.x, $0.location.y - lastPoint.location.y) < 5
        })
        guard held else { return nil }

        let body = externalHeld == true ? raw : raw.filter { end - $0.timeOffset > 0.5 }
        let pts = (body.count > 3 ? body : raw).map(\.location)
        guard let first = pts.first, let last = pts.last else { return nil }
        let length = zip(pts, pts.dropFirst()).reduce(CGFloat(0)) { $0 + dist($1.0, $1.1) }
        guard length > 24 else { return nil }
        let chord = dist(first, last)

        var outline: [CGPoint]
        var sharp = false
        if chord > length * 0.9 {
            outline = [first, last]
        } else if chord < length * 0.22 {
            let box = bounds(pts)
            let diag = hypot(box.width, box.height)
            var corners = rdp(pts + [first], epsilon: max(diag * 0.08, 5))
            if corners.count > 1, dist(corners.first!, corners.last!) < 1 { corners.removeLast() }
            corners = removeFlatCorners(corners)
            switch corners.count {
            case 3:
                outline = corners + [corners[0]]
                sharp = true
            case 4:
                outline = (isAxisAligned(corners) ? rectCorners(box) : corners)
                outline.append(outline[0])
                sharp = true
            default:
                outline = ellipse(in: box)
            }
        } else {
            return nil
        }

        let template = raw[raw.count / 2]
        var points: [PKStrokePoint] = []
        var t: TimeInterval = 0
        func add(_ p: CGPoint) {
            points.append(PKStrokePoint(location: p, timeOffset: t, size: template.size, opacity: template.opacity,
                                        force: template.force, azimuth: template.azimuth, altitude: template.altitude))
            t += 0.004
        }
        for (a, b) in zip(outline, outline.dropFirst()) {
            if sharp { add(a); add(a) }
            let n = max(Int(dist(a, b) / 3), 1)
            for k in 0..<n { add(CGPoint(x: a.x + (b.x - a.x) * CGFloat(k) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat(k) / CGFloat(n))) }
        }
        if let l = outline.last { add(l); if sharp { add(l); add(l) } }

        let path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
        return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask)
    }

    // MARK: Géométrie

    private static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private static func bounds(_ pts: [CGPoint]) -> CGRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Ramer–Douglas–Peucker : garde les sommets significatifs.
    private static func rdp(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2, let a = pts.first, let b = pts.last else { return pts }
        var maxD: CGFloat = 0, index = 0
        for i in 1..<(pts.count - 1) {
            let d = distanceToSegment(pts[i], a, b)
            if d > maxD { maxD = d; index = i }
        }
        guard maxD > epsilon else { return [a, b] }
        let left = rdp(Array(pts[0...index]), epsilon: epsilon)
        let right = rdp(Array(pts[index...]), epsilon: epsilon)
        return Array(left.dropLast()) + right
    }

    private static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return dist(p, a) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return dist(p, CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }

    /// Supprime les sommets presque plats (angle > 155°), dus au point de départ en milieu de côté.
    private static func removeFlatCorners(_ c: [CGPoint]) -> [CGPoint] {
        var corners = c
        var changed = true
        while changed && corners.count > 3 {
            changed = false
            for i in corners.indices {
                let p = corners[(i + corners.count - 1) % corners.count], q = corners[i], r = corners[(i + 1) % corners.count]
                let v1 = CGPoint(x: p.x - q.x, y: p.y - q.y), v2 = CGPoint(x: r.x - q.x, y: r.y - q.y)
                let cos = (v1.x * v2.x + v1.y * v2.y) / max(hypot(v1.x, v1.y) * hypot(v2.x, v2.y), 0.001)
                if cos < -0.906 { corners.remove(at: i); changed = true; break }
            }
        }
        return corners
    }

    private static func isAxisAligned(_ c: [CGPoint]) -> Bool {
        for i in c.indices {
            let a = c[i], b = c[(i + 1) % c.count]
            let angle = abs(atan2(b.y - a.y, b.x - a.x)) * 180 / .pi
            let off = min(angle.truncatingRemainder(dividingBy: 90), 90 - angle.truncatingRemainder(dividingBy: 90))
            if off > 14 { return false }
        }
        return true
    }

    private static func rectCorners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    private static func ellipse(in r: CGRect) -> [CGPoint] {
        var rect = r
        let ratio = r.width / max(r.height, 1)
        if ratio > 0.85 && ratio < 1.18 {   // presque rond → cercle parfait
            let d = (r.width + r.height) / 2
            rect = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
        }
        return (0...72).map { i in
            let a = CGFloat(i) / 72 * 2 * .pi
            return CGPoint(x: rect.midX + rect.width / 2 * cos(a), y: rect.midY + rect.height / 2 * sin(a))
        }
    }
}

enum DashMaker {
    static func dashes(from stroke: PKStroke) -> [PKStroke] {
        let width = stroke.path.first?.size.width ?? 3
        let dash = max(8, width * 3), gap = max(6, width * 2.2)
        var result: [PKStroke] = []
        var segment: [PKStrokePoint] = []
        var acc: CGFloat = 0
        var drawingDash = true
        var last: CGPoint?

        func flush() {
            if segment.count > 1 {
                let path = PKStrokePath(controlPoints: segment, creationDate: stroke.path.creationDate)
                result.append(PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask))
            }
            segment = []
        }

        for p in stroke.path.interpolatedPoints(by: .distance(1.5)) {
            if let l = last { acc += hypot(p.location.x - l.x, p.location.y - l.y) }
            last = p.location
            if drawingDash {
                segment.append(p)
                if acc >= dash { flush(); drawingDash = false; acc = 0 }
            } else if acc >= gap {
                drawingDash = true
                acc = 0
                segment = [p]
            }
        }
        flush()
        return result.isEmpty ? [stroke] : result
    }
}
