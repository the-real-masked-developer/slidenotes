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


/// Mode cours : comparaison locale de la structure, indépendante de l'exposition globale.
enum SlideChange {
    static let width = 96
    static let height = 64
    static let count = width * height
    static let analysisInterval: TimeInterval = 1

    static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == count, b.count == count else { return a != b }
        // Un petit déplacement du contour ne doit pas transformer les lettres en changement de page.
        // On garde le meilleur alignement parmi les translations d'une cellule.
        let gain = contrastGain(reference: a, observed: b)
        if !hasChange(a, b, gain: 1, dx: 0, dy: 0) || !hasChange(a, b, gain: gain, dx: 0, dy: 0) { return false }
        for dy in -1...1 {
            for dx in -1...1 where dx != 0 || dy != 0 {
                if !hasChange(a, b, gain: 1, dx: dx, dy: dy) || !hasChange(a, b, gain: gain, dx: dx, dy: dy) { return false }
            }
        }
        return true
    }

    private static func contrastGain(reference: [UInt8], observed: [UInt8]) -> Double {
        func range(_ values: [UInt8]) -> Double {
            var histogram = [Int](repeating: 0, count: 256)
            for value in values { histogram[Int(value)] += 1 }
            func percentile(_ rank: Int) -> Int {
                var accumulated = 0
                for i in histogram.indices {
                    accumulated += histogram[i]
                    if accumulated > rank { return i }
                }
                return 255
            }
            return Double(percentile(count * 99 / 100) - percentile(count / 100))
        }
        let r = range(reference), o = range(observed)
        guard r >= 40, o >= 40 else { return 1 }
        return min(1.5, max(0.67, r / o))
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func hasChange(_ a: [UInt8], _ b: [UInt8], gain: Double, dx: Int, dy: Int) -> Bool {
        // Écart signé : compensation de l'exposition et des bandes horizontales/verticales
        // d'un écran filmé (rolling shutter). Le contenu local demeure dans le résidu.
        let w = width - 2, h = height - 2
        var residual = [Int](repeating: 0, count: w * h)
        var rowOffsets = [Int](repeating: 0, count: h)
        for y in 0..<h {
            var row = [Int]()
            row.reserveCapacity(w)
            for x in 0..<w {
                let ai = (y + 1) * width + x + 1
                let bi = (y + 1 + dy) * width + x + 1 + dx
                row.append(Int(a[ai]) - Int((Double(b[bi]) * gain).rounded()))
            }
            let offset = median(row)
            rowOffsets[y] = offset
            for x in 0..<w { residual[y * w + x] = row[x] - offset }
        }
        for x in 0..<w {
            let offset = median((0..<h).map { residual[$0 * w + x] })
            for y in 0..<h {
                let ai = (y + 1) * width + x + 1
                let bi = (y + 1 + dy) * width + x + 1 + dx
                // Le moniteur peut saturer au noir ou au blanc ; comparer la valeur
                // attendue après écrêtage plutôt que pénaliser une saturation normale.
                let predicted = min(255.0, max(0.0, (Double(a[ai]) - Double(rowOffsets[y] + offset)) / gain))
                residual[y * w + x] = Int(((predicted - Double(b[bi])) * gain).rounded())
            }
        }
        // Les petits changements de texte sont concentrés dans quelques régions.
        // Un bruit isolé ou un petit pointeur ne suffit pas à lui seul.
        let tile = 8, tilesX = (w + tile - 1) / tile
        var regions = [Int](repeating: 0, count: tilesX * ((h + tile - 1) / tile))
        for y in 0..<h {
            for x in 0..<w where abs(residual[y * w + x]) >= 22 {
                regions[(y / tile) * tilesX + x / tile] += 1
            }
        }
        let meaningful = regions.filter { $0 >= 5 }
        return meaningful.reduce(0, +) >= 20 && (meaningful.count >= 2 || meaningful.contains { $0 >= 24 })
    }

    /// Une observation isolée ne déclenche jamais une photo. Deux observations cohérentes,
    /// toutes deux différentes de la dernière photo réussie, sont nécessaires.
    struct Confirmation {
        private var candidate: [UInt8]?

        mutating func reset() { candidate = nil }

        mutating func observe(_ current: [UInt8]?, lastShot: [UInt8]?) -> Bool {
            guard let current, current.count == SlideChange.count,
                  lastShot.map({ SlideChange.differs($0, current) }) ?? true else {
                reset()
                return false
            }
            if let candidate, !SlideChange.differs(candidate, current) { return true }
            candidate = current
            return false
        }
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

