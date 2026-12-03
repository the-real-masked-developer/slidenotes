import Foundation
import CoreGraphics

/// Découpe sans perte de caractères, avec préférence pour une frontière de ligne.
enum TextChunks {
    static func split(_ text: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var result: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex, let newline = text[start..<end].lastIndex(of: "\n"),
               text.distance(from: start, to: newline) > limit / 2 {
                end = text.index(after: newline)
            }
            result.append(String(text[start..<end]))
            start = end
        }
        return result
    }
}

/// Le sous-dossier évite de mélanger les archives et les documents actifs.
enum BackupDestination {
    static func resolve(_ selected: URL, library: URL) -> URL {
        let source = library.standardizedFileURL.resolvingSymlinksInPath()
        let chosen = selected.standardizedFileURL.resolvingSymlinksInPath()
        let isNotebookFolder = chosen.deletingLastPathComponent().path == source.path
            && UUID(uuidString: chosen.lastPathComponent) != nil
        return chosen.path == source.path || isNotebookFolder
            ? selected.appendingPathComponent("Sauvegardes", isDirectory: true) : selected
    }
}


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

/// « Gribouiller pour effacer » : un vrai va-et-vient serré (≥ 4 allers-retours qui balaient presque toute la zone).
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
        return full >= 8 && length > span * 6 && cross <= span * 0.9
    }
}

/// Réorganisation des couleurs par glisser : espace d'insertion visé, puis position finale.
enum ReorderMath {
    /// Espace d'insertion (0…count) pour un élément parti de `from` et glissé de `dx` (cases de largeur `slot`).
    static func gap(from: Int, dx: CGFloat, slot: CGFloat, count: Int) -> Int {
        let position: CGFloat = (CGFloat(from) + 0.5) * slot + dx
        let index = Int(position / slot + 0.5)
        return min(max(index, 0), count)
    }
    /// Indice final après « retirer puis insérer », ou nil si l'élément ne bouge pas.
    static func destination(from: Int, gap: Int) -> Int? {
        guard gap != from, gap != from + 1 else { return nil }
        return gap > from ? gap - 1 : gap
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

/// Couverture : étiquette du titre réellement utilisée et couleur du texte (règles testées en CI).
enum CoverLayout {
    static let labels: [String] = ["card", "capsule", "tag", "ribbon", "outline", "none"]
    static let styles: [String] = ["classic", "minimal", "band", "framed", "gradient", "notebook"]

    /// Étiquette de chaque style quand on n'en choisit pas (« Auto »).
    static func styleDefault(_ style: String?) -> String {
        switch style ?? "classic" {
        case "classic", "notebook": return "card"
        case "minimal", "band", "framed", "gradient": return "none"
        default: return "card"
        }
    }

    /// Étiquette affichée : celle choisie si elle est connue, sinon celle du style (ancien fichier, valeur inconnue).
    static func label(style: String?, chosen: String?) -> String {
        if let chosen, labels.contains(chosen) { return chosen }
        return styleDefault(style)
    }

    /// Le titre est-il posé directement sur la couleur du carnet (texte blanc) ? Sinon : sur le papier
    /// (étiquette pleine, ou style à fond papier) avec un texte foncé — clair si le papier est « Nuit ».
    static func titleOnColor(style: String?, label: String) -> Bool {
        guard label == "none" || label == "outline" else { return false }
        return (style ?? "classic") != "framed"
    }

    /// Couleur du texte : clair sur la couleur du carnet ou sur un papier sombre, foncé sinon.
    static func lightText(style: String?, label: String, darkPaper: Bool) -> Bool {
        titleOnColor(style: style, label: label) || darkPaper
    }
}
