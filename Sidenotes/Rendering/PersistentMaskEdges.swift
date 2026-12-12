import Foundation
import CoreGraphics

/// Aplatissement conservateur en pixels de tuile ; le masque reste un
/// CGPath canonique dans le carnet. Fermeture implicite comme CGPath.fill.
/// Aucun raster CPU : les segments orientés sont évalués au fragment GPU.
enum PersistentMaskEdges {
    static let tolerance: CGFloat = 0.125
    static let limit = 512

    static func make(_ path: CGPath, rect: CGRect, scale: CGFloat) -> [SIMD4<Float>]? {
        guard scale.isFinite, scale > 0, rect.width.isFinite, rect.height.isFinite,
              rect.minX.isFinite, rect.minY.isFinite, rect.width > 0, rect.height > 0 else { return nil }
        var edges: [SIMD4<Float>] = []
        var cursor: CGPoint?, start: CGPoint?
        var valid = true
        var visited = 0
        let height = rect.height * scale
        func local(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - rect.minX) * scale, y: (p.y - rect.minY) * scale)
        }
        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x-b.x, a.y-b.y) }
        func chord(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x-a.x)*t, y: a.y + (b.y-a.y)*t)
        }
        func line(_ a: CGPoint, _ b: CGPoint) {
            guard valid else { return }
            visited += 1
            guard visited <= 8192 else { valid = false; return }
            // Les arêtes à droite sont nécessaires au winding, même hors tuile.
            guard [a.x,a.y,b.x,b.y].allSatisfy({ $0.isFinite && abs($0) <= 32768 }) else { valid = false; return }
            guard a != b, max(a.y,b.y) >= -1, min(a.y,b.y) <= height + 1,
                  max(a.x,b.x) >= -1 else { return }
            guard edges.count < limit else { valid = false; return }
            edges.append(SIMD4(Float(a.x),Float(a.y),Float(b.x),Float(b.y)))
        }
        func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, depth: Int) {
            guard valid else { return }
            visited += 1
            guard visited <= 8192 else { valid = false; return }
            guard [a,b,c,d].allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { valid = false; return }
            // Borne de l'erreur par les contrôles de la différence Bézier-corde.
            if max(distance(b,chord(a,d,1.0/3)), distance(c,chord(a,d,2.0/3))) <= tolerance {
                line(a,d); return
            }
            guard depth < 12 else { valid = false; return }
            let ab = midpoint(a,b), bc = midpoint(b,c), cd = midpoint(c,d)
            let abc = midpoint(ab,bc), bcd = midpoint(bc,cd), mid = midpoint(abc,bcd)
            cubic(a,ab,abc,mid,depth: depth+1)
            cubic(mid,bcd,cd,d,depth: depth+1)
        }
        func close() {
            if let a = cursor, let b = start { line(a,b); cursor = b }
        }
        path.applyWithBlock { pointer in
            guard valid else { return }
            let e = pointer.pointee
            switch e.type {
            case .moveToPoint:
                close()
                let p = local(e.points[0]); cursor = p; start = p
            case .addLineToPoint:
                guard let a = cursor else { valid = false; return }
                let b = local(e.points[0]); line(a,b); cursor = b
            case .addQuadCurveToPoint:
                guard let a = cursor else { valid = false; return }
                let b = local(e.points[0]), c = local(e.points[1])
                cubic(a,chord(a,b,2.0/3),chord(c,b,2.0/3),c,depth: 0); cursor = c
            case .addCurveToPoint:
                guard let a = cursor else { valid = false; return }
                let d = local(e.points[2])
                cubic(a,local(e.points[0]),local(e.points[1]),d,depth: 0); cursor = d
            case .closeSubpath: close()
            @unknown default: valid = false
            }
        }
        close()
        return valid ? edges : nil
    }
}
