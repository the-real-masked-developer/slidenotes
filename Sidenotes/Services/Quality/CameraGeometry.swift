import Foundation
import CoreGraphics

/// Conversion du rectangle Pencil vers la photo originale, indépendante de l'échelle de la vue.
enum CameraCropGeometry {
    static func normalizedRect(from a: CGPoint, to b: CGPoint, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        func n(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, p.x / imageSize.width)), y: min(1, max(0, p.y / imageSize.height)))
        }
        let x = n(a), y = n(b)
        return CGRect(x: min(x.x, y.x), y: min(x.y, y.y), width: abs(x.x - y.x), height: abs(x.y - y.y))
    }
    static func isValid(_ r: CGRect) -> Bool {
        r.width > 0.001 && r.height > 0.001 && r.minX >= 0 && r.minY >= 0 && r.maxX <= 1.000001 && r.maxY <= 1.000001
    }
}


/// Mode cours : la diapo visée est-elle une NOUVELLE diapo (et pas celle déjà prise) ?
/// Empreinte = petite grille de luminosités (24 × 16) de la zone de la diapo.
enum SlideChange {
    /// Différent si au moins 6 % des cases ont changé nettement (texte ajouté, nouvelle diapo),
    /// ou si la luminosité moyenne a beaucoup changé. Le bruit de la caméra et les petites variations de lumière ne comptent pas.
    static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return true }
        var changed = 0
        var sumA = 0, sumB = 0
        for i in 0..<a.count {
            let d = abs(Int(a[i]) - Int(b[i]))
            if d > 28 { changed += 1 }
            sumA += Int(a[i]); sumB += Int(b[i])
        }
        let meanShift = abs(sumA - sumB) / a.count
        return changed * 100 >= a.count * 6 || meanShift > 40
    }
}

/// Détection des diapos à la caméra : note d'un quadrilatère candidat (coins en pixels : haut-gauche, haut-droite,
/// bas-droite, bas-gauche). Favorise une forme de diapo (16:9, 16:10, 4:3, même vue un peu de côté), assez grande,
/// régulière, et pas collée aux bords de la photo (souvent le cadre de la photo elle-même).
enum SlideShape {
    static let ratios: [Double] = [16.0 / 9.0, 16.0 / 10.0, 4.0 / 3.0]

    static func score(corners c: [CGPoint], image: CGSize, confidence: Double) -> Double {
        guard c.count == 4, image.width > 0, image.height > 0 else { return 0 }
        let top: Double = dist(c[0], c[1])
        let bottom: Double = dist(c[3], c[2])
        let left: Double = dist(c[0], c[3])
        let right: Double = dist(c[1], c[2])
        let w: Double = (top + bottom) / 2
        let h: Double = (left + right) / 2
        guard w > 1, h > 1 else { return 0 }
        // Aire (formule du lacet), en part de la photo.
        var twice: Double = 0
        for i in 0..<4 {
            let p: CGPoint = c[i]
            let q: CGPoint = c[(i + 1) % 4]
            twice += Double(p.x) * Double(q.y) - Double(q.x) * Double(p.y)
        }
        let total: Double = Double(image.width) * Double(image.height)
        let area: Double = abs(twice) / 2 / total
        guard area > 0.005 else { return 0 }
        // Forme : écart au format de diapo le plus proche (échelle logarithmique).
        let r: Double = w / h
        var gap: Double = 10
        for t in ratios { gap = min(gap, abs(log(r / t))) }
        let shape: Double = 0.55 + 0.45 * exp(-(gap * gap) / 0.08)
        // Côtés opposés très différents : sans doute pas une diapo (reflet, table, fenêtre en biais).
        let skewW: Double = max(top, bottom) / max(min(top, bottom), 1)
        let skewH: Double = max(left, right) / max(min(left, right), 1)
        let regular: Double = (skewW + skewH - 2) > 1.2 ? 0.6 : 1
        // Collé à trois bords ou plus : le cadre de la photo, pas l'écran.
        let mx: Double = Double(image.width) * 0.012
        let my: Double = Double(image.height) * 0.012
        var onEdge = 0
        for p in c {
            let x = Double(p.x), y = Double(p.y)
            if x < mx || x > Double(image.width) - mx || y < my || y > Double(image.height) - my { onEdge += 1 }
        }
        let edge: Double = onEdge >= 3 ? 0.6 : 1
        return confidence * area.squareRoot() * shape * regular * edge
    }

    private static func dist(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        return (dx * dx + dy * dy).squareRoot()
    }
}


/// Photo demandée par un autre appareil (le Mac demande, l'iPhone ou l'iPad la prend) : faut-il proposer d'y répondre ?
enum CaptureRequestRules {
    /// Une demande vaut 3 minutes : plus tard, elle est oubliée (rien ne s'affiche des heures après).
    static let lifetime: TimeInterval = 180

    static func shouldAnswer(requestDevice: String, myDevice: String, requestDate: Date, now: Date, alreadyHandled: Bool) -> Bool {
        let age: TimeInterval = now.timeIntervalSince(requestDate)
        return !alreadyHandled && requestDevice != myDevice && age < lifetime && age > -60
    }
}

