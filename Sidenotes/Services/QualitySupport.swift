import Foundation
import CoreGraphics

/// Valeurs d'affichage, indépendantes du texte OCR conservé.
enum CaptureDisplayDefaults {
    static let schemaText = false
    static func resolvedSchemaText(notebook: Bool?, device: Bool?) -> Bool {
        notebook ?? device ?? schemaText
    }
}

/// Profil manuel, sans modification de la fréquence matérielle du Pencil.
enum EnergyProfile: String, CaseIterable, Identifiable {
    static let key = "energy.profile"
    case performance, balanced, endurance
    var id: String { rawValue }
    static var stored: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .balanced
    }
    var title: String {
        switch self {
        case .performance: return "Performance"
        case .balanced: return "Équilibré"
        case .endurance: return "Autonomie maximale"
        }
    }
    var sampleInterval: TimeInterval {
        switch self {
        case .performance: return 0
        case .balanced: return 1.0 / 120
        case .endurance: return 1.0 / 60
        }
    }
    var previewFPS: Int { self == .performance ? 120 : 60 }

    /// Une pression significative, une inflexion ou un déplacement important
    /// justifient un échantillon hors cadence. Seuils expérimentaux.
    func keepIntermediate(elapsed: TimeInterval, distance: CGFloat, pressureDelta: CGFloat,
                          turn: CGFloat, tiltDelta: CGFloat) -> Bool {
        sampleInterval == 0 || elapsed >= sampleInterval ||
        distance >= 5 || pressureDelta >= 0.06 || turn >= .pi / 8 || tiltDelta >= 0.12
    }
}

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

/// Politique déterministe de persistance : aucune échéance tant que le lot est vide.
struct SaveBatch {
    static let maxDelay: TimeInterval = 1200
    static let retryDelay: TimeInterval = 10
    private(set) var firstChange: TimeInterval?
    var isDirty: Bool { firstChange != nil }

    mutating func record(at now: TimeInterval) {
        if firstChange == nil { firstChange = now }
    }

    func delay(at now: TimeInterval) -> TimeInterval? {
        firstChange.map { max(0, Self.maxDelay - (now - $0)) }
    }

    mutating func markSaved() { firstChange = nil }
}

/// Déplacement minimal pour garder un cadre dans sa page. Un objet plus grand garde son contenu :
/// il s'aligne sur la marge haute/gauche, l'appelant décide du redimensionnement éventuel.
enum PageContainment {
    static func translation(for frame: CGRect, in page: CGSize, inset: CGFloat) -> CGPoint {
        let mx = min(max(inset, 0), max(page.width / 2, 0))
        let my = min(max(inset, 0), max(page.height / 2, 0))
        let x = min(max(frame.minX, mx), max(mx, page.width - mx - frame.width))
        let y = min(max(frame.minY, my), max(my, page.height - my - frame.height))
        return CGPoint(x: x - frame.minX, y: y - frame.minY)
    }
}

/// Insérer dans la suite des cadres : les éléments intermédiaires se décalent
/// et les cadres vides restent des emplacements. Aucun objet ne disparaît.
enum LectureSlotInsertion {
    static func moving<T>(_ values: [T?], from: Int, to: Int) -> [T?]? {
        guard values.indices.contains(from), values.indices.contains(to), let value = values[from] else { return nil }
        var result = values
        result.remove(at: from)
        result.insert(value, at: to)
        return result
    }
}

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

/// Prévenir l'extinction sans sondage périodique ; -1 signifie batterie inconnue.
enum EmergencySavePolicy {
    static func needsSave(level: Float, charging: Bool) -> Bool {
        !charging && level >= 0 && level <= 0.05
    }

    /// Une notification lors de l'entrée en zone critique, puis au seuil de 1 %.
    /// Une mesure inconnue ne réarme pas les seuils déjà franchis.
    struct Tracker {
        private var previousBand = 0

        mutating func crossed(level: Float, charging: Bool) -> Bool {
            guard level >= 0 else { return false }
            let band = charging || level > 0.05 ? 0 : (level <= 0.01 ? 2 : 1)
            defer { previousBand = band }
            return band > previousBand
        }
    }
}

/// Une archive réussie ne valide que la génération réellement capturée.
/// Les changements survenus pendant son écriture restent à sauvegarder.
struct BackupRevisions {
    private(set) var dirty: [UUID: UInt64] = [:]
    private var revision: UInt64 = 0

    init(pending: [UUID] = []) {
        for id in pending { markChanged(id) }
    }

    mutating func markChanged(_ id: UUID) {
        revision &+= 1
        dirty[id] = revision
    }

    @discardableResult
    mutating func markSaved(_ id: UUID, revision captured: UInt64?) -> Bool {
        guard dirty[id] == captured else { return false }
        dirty.removeValue(forKey: id)
        return true
    }
}

/// Le sous-dossier évite de mélanger les archives et les documents actifs.
enum BackupDestination {
    static func isOutsideLibrary(_ destination: URL, library: URL) -> Bool {
        let source = library.standardizedFileURL.resolvingSymlinksInPath().path
        let chosen = destination.standardizedFileURL.resolvingSymlinksInPath().path
        return chosen != source && !chosen.hasPrefix(source + "/")
    }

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

    /// Déplacement relatif par identifiants : si un élément a disparu, annuler sans modifier la liste.
    static func movingIDs<T: Hashable>(_ values: [T], selected: Set<T>, target: T, after: Bool) -> [T] {
        let known = Set(values)
        guard known.count == values.count, !selected.isEmpty, selected.isSubset(of: known),
              let index = values.firstIndex(of: target) else { return values }
        let sources = IndexSet(values.indices.filter { selected.contains(values[$0]) })
        return moving(values, sources: sources, gap: index + (after ? 1 : 0))
    }

    /// Même sémantique que Array.move : le gap est exprimé avant retrait.
    static func moving<T>(_ values: [T], sources: IndexSet, gap: Int) -> [T] {
        let bounded = min(max(gap, 0), values.count)
        let indices = sources.filter { values.indices.contains($0) }
        let moving = indices.map { values[$0] }
        let removed = Set(indices)
        var result = values.indices.filter { !removed.contains($0) }.map { values[$0] }
        let destination = bounded - indices.filter { $0 < bounded }.count
        result.insert(contentsOf: moving, at: destination)
        return result
    }
}

enum PagePullMath {
    static func overscroll(offset: CGFloat, viewport: CGFloat, content: CGFloat,
                           leading: CGFloat, trailing: CGFloat) -> CGFloat {
        let end = max(-leading, content - viewport + trailing)
        return max(0, offset - end)
    }

    static func progress(armed: Bool, overscroll: CGFloat, forward: CGFloat,
                         cross: CGFloat, threshold: CGFloat) -> CGFloat {
        guard armed, threshold > 0, forward > abs(cross) else { return 0 }
        return min(1, max(0, min(overscroll, forward) / threshold))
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
    static let labels: [String] = ["card", "capsule", "tag", "ribbon", "outline", "none", "cartouche", "finePill"]
    static let styles: [String] = ["classic", "minimal", "band", "framed", "gradient", "notebook", "edition", "silence", "colophon", "intervalle"]

    /// Rayon de 5 px sur la vignette de référence HTML de 190 px.
    static func studioCartoucheRadius(width: CGFloat) -> CGFloat { width * 5 / 190 }

    static func studioLightText(_ hex: String) -> Bool {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard raw.count == 6, let rgb = UInt32(raw, radix: 16) else { return true }
        func channel(_ shift: UInt32) -> Double {
            let v = Double((rgb >> shift) & 255) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0) <= 0.37
    }

    /// Étiquette de chaque style quand on n'en choisit pas (« Auto »).
    static func styleDefault(_ style: String?) -> String {
        switch style ?? "classic" {
        case "classic", "notebook": return "card"
        case "minimal", "band", "framed", "gradient", "edition", "silence", "colophon", "intervalle": return "none"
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
        guard label == "none" || label == "outline" || label == "finePill" else { return false }
        return !["framed", "edition", "intervalle"].contains(style ?? "classic")
    }

    /// Couleur du texte : clair sur la couleur du carnet ou sur un papier sombre, foncé sinon.
    static func lightText(style: String?, label: String, darkPaper: Bool) -> Bool {
        label != "cartouche" && (titleOnColor(style: style, label: label) || darkPaper)
    }
}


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



/// Ordre des objets de page (fond → premier plan), déterministe même si
/// plusieurs appareils ont attribué le même rang. Les nouveaux objets sans
/// rang sont ajoutés au-dessus des rangs existants.
enum ObjectLayerOrder {
    enum Action { case front, back, forward, backward }
    // Repères virtuels, jamais stockés comme objets ni sélectionnés au lasso.
    static let keyboardBoundary = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let inkBoundary = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    static func moveWithinPlanes(_ order: [UUID], selected: Set<UUID>, action: Action) -> [UUID] {
        guard let keyboard = order.firstIndex(of: keyboardBoundary),
              let ink = order.firstIndex(of: inkBoundary), keyboard < ink else {
            return move(order, selected: selected, action: action)
        }
        let behind = move(Array(order[..<keyboard]), selected: selected, action: action)
        let middle = move(Array(order[(keyboard + 1)..<ink]), selected: selected, action: action)
        let front = move(Array(order[(ink + 1)...]), selected: selected, action: action)
        return behind + [keyboardBoundary] + middle + [inkBoundary] + front
    }
    static func sorted(_ entries: [(UUID, Int?)]) -> [UUID] {
        entries.enumerated().sorted { a, b in
            switch (a.element.1, b.element.1) {
            case let (x?, y?): return x == y ? a.offset < b.offset : x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map { $0.element.0 }
    }

    static func move(_ order: [UUID], selected: Set<UUID>, action: Action) -> [UUID] {
        var result = order
        switch action {
        case .front: return order.filter { !selected.contains($0) } + order.filter { selected.contains($0) }
        case .back: return order.filter { selected.contains($0) } + order.filter { !selected.contains($0) }
        case .forward:
            guard result.count > 1 else { return result }
            for i in stride(from: result.count - 2, through: 0, by: -1) {
                if selected.contains(result[i]) && !selected.contains(result[i + 1]) { result.swapAt(i, i + 1) }
            }
        case .backward:
            guard result.count > 1 else { return result }
            for i in 1..<result.count {
                if selected.contains(result[i]) && !selected.contains(result[i - 1]) { result.swapAt(i, i - 1) }
            }
        }
        return result
    }
}

/// Compagnon : la marche « chenille arpenteuse » du trombone déplié (règles testées en CI).
/// Un pas : la queue avance (le corps fait une bosse), puis la tête avance (le corps se remet à plat).
/// `steps` pas à l'aller, puis demi-tour et autant au retour : il revient exactement à sa place.
enum InchwormMath {
    private static func ease(_ q: Double) -> Double { q * q * (3 - 2 * q) }

    /// Queue et tête (abscisses) pendant l'aller, après `t` pas (corps de longueur `length`, pas de `step`).
    static func forward(_ t: Double, length: Double, step: Double) -> (tail: Double, head: Double) {
        let tt: Double = max(t, 0)
        let k: Double = floor(tt)
        let p: Double = tt - k
        if p < 0.5 {
            let span: Double = length - step * ease(p / 0.5)
            let head: Double = k * step + length / 2
            return (head - span, head)
        }
        let span: Double = length - step + step * ease((p - 0.5) / 0.5)
        let tail: Double = k * step + step - length / 2
        return (tail, tail + span)
    }

    /// Position complète : aller (t de 0 à steps), puis retour (t de steps à 2 × steps), et hauteur de la bosse.
    static func pose(t: Double, length: Double, step: Double, steps: Int) -> (tail: Double, head: Double, hump: Double) {
        let n: Double = Double(steps)
        let tt: Double = min(max(t, 0), 2 * n)
        var tail: Double
        var head: Double
        if tt <= n {
            let f = forward(tt, length: length, step: step)
            tail = f.tail; head = f.head
        } else {
            // Demi-tour : même marche, en miroir ; la tête est maintenant à gauche.
            let f = forward(tt - n, length: length, step: step)
            tail = n * step - f.tail; head = n * step - f.head
        }
        let span: Double = abs(head - tail)
        let hump: Double = 0.5 * max(length * length - span * span, 0).squareRoot()
        return (tail, head, hump)
    }
}

/// Le fil du trombone (boîte 28 × 60, comme `PaperclipWire`) : lignes et quarts de cercle, du bout intérieur A
/// au bout extérieur B. Sert à le déplier pour de vrai (figure « chenille »).
enum PaperclipGeometry {
    private enum Piece {
        case line(CGPoint, CGPoint)
        case arc(CGPoint, Double, Double, Double)      // centre, rayon, angle de départ, angle d'arrivée (y vers le bas)
    }
    private static let pieces: [Piece] = [
        .line(CGPoint(x: 11, y: 42), CGPoint(x: 11, y: 17)),
        .arc(CGPoint(x: 15, y: 17), 4, Double.pi, 1.5 * Double.pi),
        .arc(CGPoint(x: 15, y: 17), 4, 1.5 * Double.pi, 2 * Double.pi),
        .line(CGPoint(x: 19, y: 17), CGPoint(x: 19, y: 50)),
        .arc(CGPoint(x: 11.5, y: 50), 7.5, 0, 0.5 * Double.pi),
        .arc(CGPoint(x: 11.5, y: 50), 7.5, 0.5 * Double.pi, Double.pi),
        .line(CGPoint(x: 4, y: 50), CGPoint(x: 4, y: 12)),
        .arc(CGPoint(x: 14, y: 12), 10, Double.pi, 1.5 * Double.pi),
        .arc(CGPoint(x: 14, y: 12), 10, 1.5 * Double.pi, 2 * Double.pi),
        .line(CGPoint(x: 24, y: 12), CGPoint(x: 24, y: 36))
    ]

    private static func length(_ p: Piece) -> Double {
        switch p {
        case .line(let a, let b):
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            return (dx * dx + dy * dy).squareRoot()
        case .arc(_, let r, let a0, let a1):
            return r * abs(a1 - a0)
        }
    }

    private static func point(_ p: Piece, _ f: Double) -> CGPoint {
        switch p {
        case .line(let a, let b):
            return CGPoint(x: Double(a.x) + Double(b.x - a.x) * f, y: Double(a.y) + Double(b.y - a.y) * f)
        case .arc(let c, let r, let a0, let a1):
            let a: Double = a0 + (a1 - a0) * f
            return CGPoint(x: Double(c.x) + r * cos(a), y: Double(c.y) + r * sin(a))
        }
    }

    /// Longueur totale du fil (unités de la boîte).
    static var totalLength: Double { pieces.reduce(0) { $0 + length($1) } }

    /// `count + 1` points également espacés le long du fil, de A à B.
    static func points(count: Int) -> [CGPoint] {
        let lengths: [Double] = pieces.map { length($0) }
        let total: Double = lengths.reduce(0, +)
        var out: [CGPoint] = []
        for k in 0...max(count, 1) {
            var d: Double = total * Double(k) / Double(max(count, 1))
            var i = 0
            while i < pieces.count - 1 && d > lengths[i] { d -= lengths[i]; i += 1 }
            out.append(point(pieces[i], min(d / lengths[i], 1)))
        }
        return out
    }
}

/// Le trombone se déplie : il bascule sur le côté (le bout B se pose au sol), puis se déroule depuis B, à plat le long
/// du sol, comme un tapis. Les longueurs entre les points sont gardées (le fil ne s'étire pas), à l'échelle près.
enum WireUnfold {
    private static func smooth(_ q: Double) -> Double {
        let x: Double = min(max(q, 0), 1)
        return x * x * (3 - 2 * x)
    }
    private static func wrap(_ a: Double) -> Double {
        var x: Double = a
        while x > Double.pi { x -= 2 * Double.pi }
        while x < -Double.pi { x += 2 * Double.pi }
        return x
    }

    /// Fil au temps `u` (0 = trombone d'origine, 1 = à plat au sol), points de A à B.
    /// - base : le trombone (points de A à B, y vers le bas), posé sur le sol (son point le plus bas).
    /// - flatLength : longueur une fois à plat ; startX : abscisse du bout B une fois à plat (A est à droite).
    static func chain(_ base: [CGPoint], u: Double, flatLength: Double, startX: Double) -> [CGPoint] {
        guard base.count >= 3 else { return base }
        let rev: [CGPoint] = Array(base.reversed())          // on part du bout B
        let m: Int = rev.count - 1
        var lengths: [Double] = []
        var angles: [Double] = []
        for i in 0..<m {
            let dx: Double = Double(rev[i + 1].x - rev[i].x), dy: Double = Double(rev[i + 1].y - rev[i].y)
            lengths.append((dx * dx + dy * dy).squareRoot())
            angles.append(atan2(dy, dx))
        }
        let total: Double = lengths.reduce(0, +)
        let e: Double = smooth(u)
        let k: Double = 1 + (flatLength / max(total, 1e-9) - 1) * e
        let tip: Double = 0.3, spread: Double = 0.7
        // 1. Il bascule vers la droite : le premier morceau (depuis B) devient horizontal, posé au sol.
        let start: Double = angles[0] + wrap(0 - angles[0]) * smooth(u / tip)
        // 2. Il se déroule depuis B : chaque pli se défait l'un après l'autre.
        let u2: Double = min(max((u - tip * 0.8) / (1 - tip * 0.8), 0), 1)
        var dirs: [Double] = [start]
        for i in 1..<m {
            let w: Double = Double(i) / Double(m)
            let a: Double = smooth(u2 * (1 + spread) - spread * w)
            dirs.append(dirs[i - 1] + wrap(angles[i] - angles[i - 1]) * (1 - a))
        }
        var q: [CGPoint] = [CGPoint(x: 0, y: 0)]
        for i in 0..<m {
            let p = q[i]
            q.append(CGPoint(x: Double(p.x) + lengths[i] * k * cos(dirs[i]), y: Double(p.y) + lengths[i] * k * sin(dirs[i])))
        }
        // Toujours posé sur le sol ; le bout B glisse jusqu'à sa place.
        let ground: Double = Double(base.map { $0.y }.max() ?? 0)
        let lowest: Double = Double(q.map { $0.y }.max() ?? 0)
        let tx: Double = Double(rev[0].x) + (startX - Double(rev[0].x)) * e
        let ty: Double = ground - lowest
        return Array(q.map { CGPoint(x: Double($0.x) + tx, y: Double($0.y) + ty) }.reversed())
    }
}

/// Compagnon, figure « yoga » (salut au soleil) : pose du corps et des petits bras à chaque étape, interpolées entre
/// les étapes (règles testées en CI). Repère du trombone dessiné (31 × 66), y vers le bas ; angles en degrés.
/// Angles « déroulés » (au-delà de ±180°) : entre deux poses, les bras passent par les côtés, comme un vrai salut.
enum YogaPoses {
    struct Frame {
        let rotation: Double        // inclinaison du corps (degrés, vers l'avant si positif)
        let stretch: Double         // étirement vers le haut
        let leftAngle: Double, leftLength: Double
        let rightAngle: Double, rightLength: Double
    }
    static let leftShoulder = CGPoint(x: 4.5, y: 22)
    static let rightShoulder = CGPoint(x: 26.5, y: 22)

    /// 0 tapis roulé dans les mains · 1 penché pour le poser · 2 il le pousse · 3 mains jointes · 4 bras vers le ciel ·
    /// 5 pince avant · 6 dos plat · 7 pince avant · 8 bras vers le ciel · 9 mains jointes · 10 petit salut ·
    /// 11 mains jointes · 12 bras relâchés.
    static let frames: [Frame] = [
        Frame(rotation: 0, stretch: 1, leftAngle: 65.4, leftLength: 26.4, rightAngle: 114.6, rightLength: 26.4),
        Frame(rotation: 35, stretch: 1, leftAngle: 65.4, leftLength: 26.4, rightAngle: 114.6, rightLength: 26.4),
        Frame(rotation: 0, stretch: 1, leftAngle: 61.2, leftLength: 22.8, rightAngle: 118.8, rightLength: 22.8),
        Frame(rotation: 0, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: -10, stretch: 1.08, leftAngle: -69.9, leftLength: 32, rightAngle: 249.9, rightLength: 32),
        Frame(rotation: 70, stretch: 1, leftAngle: -265, leftLength: 26, rightAngle: 445, rightLength: 26),
        Frame(rotation: 40, stretch: 1, leftAngle: -280, leftLength: 20, rightAngle: 460, rightLength: 20),
        Frame(rotation: 70, stretch: 1, leftAngle: -265, leftLength: 26, rightAngle: 445, rightLength: 26),
        Frame(rotation: -10, stretch: 1.08, leftAngle: -69.9, leftLength: 32, rightAngle: 249.9, rightLength: 32),
        Frame(rotation: 0, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: 14, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: 0, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: 0, stretch: 1, leftAngle: 100, leftLength: 14, rightAngle: 80, rightLength: 14)
    ]

    /// Pose à l'étape `step` (fractionnaire : entre deux étapes), bornée aux étapes existantes.
    static func frame(at step: Double) -> Frame {
        let last: Double = Double(frames.count - 1)
        let s: Double = min(max(step, 0), last)
        let i: Int = min(Int(s.rounded(.down)), frames.count - 2)
        let t: Double = s - Double(i)
        let a = frames[i], b = frames[i + 1]
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return Frame(rotation: mix(a.rotation, b.rotation), stretch: mix(a.stretch, b.stretch),
                     leftAngle: mix(a.leftAngle, b.leftAngle), leftLength: mix(a.leftLength, b.leftLength),
                     rightAngle: mix(a.rightAngle, b.rightAngle), rightLength: mix(a.rightLength, b.rightLength))
    }

    static func reach(from shoulder: CGPoint, angle: Double, length: Double) -> CGPoint {
        let r: Double = angle * Double.pi / 180
        return CGPoint(x: Double(shoulder.x) + length * cos(r), y: Double(shoulder.y) + length * sin(r))
    }

    /// Mains gauche et droite à l'étape `step`.
    static func hands(at step: Double) -> (left: CGPoint, right: CGPoint) {
        let f = frame(at: step)
        return (reach(from: leftShoulder, angle: f.leftAngle, length: f.leftLength),
                reach(from: rightShoulder, angle: f.rightAngle, length: f.rightLength))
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

/// Où garder une donnée prévue pour le trousseau.
/// Sur un Mac où l'app est installée sans compte développeur Apple, le trousseau refuse l'app (erreur -34018) :
/// les données sans secret (signet du dossier de la bibliothèque) vont dans les préférences de l'app,
/// les secrets (clés API, jetons) restent en mémoire seulement : jamais écrits sur le disque.
enum SecretPlacement: Equatable {
    case keychain, preferences, memory

    static func choose(keychainAvailable: Bool, secret: Bool) -> SecretPlacement {
        if keychainAvailable { return .keychain }
        return secret ? .memory : .preferences
    }
}

/// Mode cours : cadres des diapos et zones de notes alignées sur une page « à cadres ».
/// Portrait : diapos à gauche (en colonne), notes à droite, rangée par rangée.
/// Paysage : diapos en haut (en rangée), notes en dessous, colonne par colonne.
/// Marges réduites dès 2 diapos : les diapos sont aussi grandes que possible (on zoome pour lire).
enum LectureGrid {
    struct Frames: Equatable {
        var slots: [CGRect]      // cadre de chaque diapo (la photo s'y ajuste)
        var notes: [CGRect]      // zone de notes alignée sur chaque diapo
        var extra: CGRect?       // place en plus pour écrire (une seule diapo)
    }

    static func margin(count: Int) -> CGFloat { count >= 2 ? 12 : 20 }
    static let gap: CGFloat = 8

    /// Rectangle d'un format donné, le plus grand possible dans `box` (centré horizontalement ;
    /// en haut de la boîte, ou centré si `centered`).
    static func fit(aspect: CGFloat, in box: CGRect, centered: Bool = true) -> CGRect {
        let a = max(aspect, 0.05)
        var w = box.width, h = w / a
        if h > box.height { h = box.height; w = h * a }
        return CGRect(x: box.minX + (box.width - w) / 2, y: centered ? box.minY + (box.height - h) / 2 : box.minY,
                      width: w, height: h)
    }

    static func frames(page: CGSize, landscape: Bool, count rawCount: Int, aspect: CGFloat, large: Bool) -> Frames {
        let n = min(max(rawCount, 1), 4)
        let m = margin(count: n), g = gap
        let inner = CGRect(x: m, y: m, width: page.width - 2 * m, height: page.height - 2 * m)
        if n == 1 && large {
            // Grande : la diapo prend la moitié haute de la page (au plus), les notes le reste.
            let slot = fit(aspect: aspect, in: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: (inner.height - g) / 2),
                           centered: false)
            return Frames(slots: [slot], notes: [],
                          extra: CGRect(x: inner.minX, y: slot.maxY + g, width: inner.width, height: inner.maxY - slot.maxY - g))
        }
        if n == 1 {
            // Compacte : un cadre normal en haut à gauche, les notes à côté puis sur toute la largeur.
            let half = landscape ? (inner.height - g) / 2 : inner.height / 2
            let slot = fit(aspect: aspect, in: CGRect(x: inner.minX, y: inner.minY, width: (inner.width - g) / 2, height: half),
                           centered: false)
            let slotRect = CGRect(x: inner.minX, y: inner.minY, width: slot.width, height: slot.height)
            let note = CGRect(x: slotRect.maxX + g, y: inner.minY, width: inner.maxX - slotRect.maxX - g, height: slotRect.height)
            return Frames(slots: [slotRect], notes: [note],
                          extra: CGRect(x: inner.minX, y: slotRect.maxY + g, width: inner.width, height: inner.maxY - slotRect.maxY - g))
        }
        var slots: [CGRect] = [], notes: [CGRect] = []
        if !landscape {
            // Rangées de même hauteur ; la colonne des diapos ne prend que la largeur utile.
            let rowH = (inner.height - CGFloat(n - 1) * g) / CGFloat(n)
            let colW0 = (inner.width - g) / 2
            let w = min(colW0, rowH * aspect), h = w / aspect
            for i in 0..<n {
                let y = inner.minY + CGFloat(i) * (rowH + g)
                slots.append(CGRect(x: inner.minX, y: y, width: w, height: h))
                notes.append(CGRect(x: inner.minX + w + g, y: y, width: inner.maxX - inner.minX - w - g, height: rowH))
            }
        } else {
            // Colonnes de même largeur ; la rangée des diapos ne prend que la hauteur utile.
            let colW = (inner.width - CGFloat(n - 1) * g) / CGFloat(n)
            let rowH0 = (inner.height - g) / 2
            let h = min(rowH0, colW / aspect), w = h * aspect
            for i in 0..<n {
                let x = inner.minX + CGFloat(i) * (colW + g)
                slots.append(CGRect(x: x + (colW - w) / 2, y: inner.minY, width: w, height: h))
                notes.append(CGRect(x: x, y: inner.minY + h + g, width: colW, height: inner.maxY - inner.minY - h - g))
            }
        }
        return Frames(slots: slots, notes: notes, extra: nil)
    }

    /// Les blocs de notes du portrait sont des unions de rectangles disjoints.
    /// Les cadres historiques restent la référence de placement des photos.
    struct NoteRegion: Equatable {
        var rectangles: [CGRect]
        var outline: [CGPoint]

        init(rectangle: CGRect) {
            rectangles = [rectangle]
            outline = [CGPoint(x: rectangle.minX, y: rectangle.minY),
                       CGPoint(x: rectangle.maxX, y: rectangle.minY),
                       CGPoint(x: rectangle.maxX, y: rectangle.maxY),
                       CGPoint(x: rectangle.minX, y: rectangle.maxY)]
        }

        init(upper: CGRect, lower: CGRect) {
            rectangles = [upper, lower]
            outline = [CGPoint(x: upper.minX, y: upper.minY),
                       CGPoint(x: upper.maxX, y: upper.minY),
                       CGPoint(x: lower.maxX, y: lower.maxY),
                       CGPoint(x: lower.minX, y: lower.maxY),
                       CGPoint(x: lower.minX, y: lower.minY),
                       CGPoint(x: upper.minX, y: lower.minY)]
        }

        func contains(_ point: CGPoint) -> Bool {
            rectangles.contains { $0.contains(point) }
        }
    }

    /// Une région par emplacement en portrait ; les rectangles historiques
    /// de paysage restent inchangés (le cas compact conserve ses deux zones).
    static func noteRegions(page: CGSize, landscape: Bool, count: Int, aspect: CGFloat, large: Bool) -> [NoteRegion] {
        let f = frames(page: page, landscape: landscape, count: count, aspect: aspect, large: large)
        let historical = f.notes + (f.extra.map { [$0] } ?? [])
        guard !landscape else { return historical.map { NoteRegion(rectangle: $0) } }

        let m = margin(count: f.slots.count)
        let right = page.width - m
        let bottom = page.height - m
        return f.slots.enumerated().map { index, slot in
            let rowBottom = index + 1 < f.slots.count ? f.slots[index + 1].minY - gap : bottom
            let split = min(rowBottom, slot.maxY + gap)
            let upper = CGRect(x: slot.maxX + gap, y: slot.minY,
                               width: max(0, right - slot.maxX - gap), height: max(0, split - slot.minY))
            let lower = CGRect(x: m, y: split, width: max(0, right - m), height: max(0, rowBottom - split))
            if upper.width > 0 && upper.height > 0 && lower.width > 0 && lower.height > 0 {
                return NoteRegion(upper: upper, lower: lower)
            }
            return NoteRegion(rectangle: upper.width > 0 && upper.height > 0 ? upper : lower)
        }
    }

    /// Cadre visé quand on lâche une diapo : celui qui contient le point (centre de la photo), sinon aucun.
    static func slot(at point: CGPoint, in frames: Frames) -> Int? {
        frames.slots.firstIndex { $0.insetBy(dx: -6, dy: -6).contains(point) }
    }

    /// Prochain cadre libre après le dernier rempli (on ne revient pas boucher un trou plus haut).
    static func nextSlot(filled: Set<Int>, count: Int) -> Int? {
        let start = (filled.max() ?? -1) + 1
        return start < count ? start : nil
    }
}

/// Géométrie persistante d'une zone clavier liée à un emplacement, jamais à une photo.
struct LectureNoteLayout: Codable, Equatable {
    let index: Int
    let bounds: CGRect
    /// Coin supérieur gauche exclu, dans les coordonnées locales du bloc.
    let cutout: CGRect?

    init(index: Int, region: LectureGrid.NoteRegion) {
        self.index = index
        let union = region.rectangles.reduce(CGRect.null) { $0.union($1) }
        bounds = union
        if region.rectangles.count == 2, let top = region.rectangles.first {
            cutout = CGRect(x: 0, y: 0, width: top.minX - union.minX, height: top.height)
        } else {
            cutout = nil
        }
    }

    var inset: CGFloat { min(6, max(0, min(bounds.width, bounds.height) / 8)) }
    var innerSize: CGSize {
        CGSize(width: max(1, bounds.width - 2 * inset), height: max(1, bounds.height - 2 * inset))
    }
    var textExclusion: CGRect? {
        guard let cutout else { return nil }
        // La marge intérieure est aussi appliquée au bord concave.
        return CGRect(x: 0, y: 0, width: min(innerSize.width, cutout.width),
                      height: min(innerSize.height, cutout.height))
    }

    func contains(_ point: CGPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        let local = CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)
        return cutout?.contains(local) != true
    }
}

/// Aspect des notes : le masque global ne détruit pas les choix fins.
struct LectureNoteAppearance: Codable, Equatable {
    var visible = true
    var fill = true
    var border = true

    func resolved(_ local: LectureNoteOverride? = nil) -> LectureNoteAppearance {
        LectureNoteAppearance(visible: visible, fill: local?.fill ?? fill, border: local?.border ?? border)
    }

    var drawsFill: Bool { visible && fill }
    var drawsBorder: Bool { visible && border }

    static func merged(base: Self?, ours: Self?, theirs: Self?) -> Self? {
        guard let ours, let theirs else { return ours == base ? theirs : ours }
        let b = base ?? Self()
        return Self(visible: ours.visible != b.visible ? ours.visible : theirs.visible,
                    fill: ours.fill != b.fill ? ours.fill : theirs.fill,
                    border: ours.border != b.border ? ours.border : theirs.border)
    }
}

struct LectureNoteOverride: Codable, Equatable {
    var fill: Bool? = nil
    var border: Bool? = nil

    static func merged(base: [Int: Self]?, ours: [Int: Self]?, theirs: [Int: Self]?) -> [Int: Self]? {
        let b = base ?? [:], o = ours ?? [:], t = theirs ?? [:]
        var result: [Int: Self] = [:]
        for index in Set(b.keys).union(o.keys).union(t.keys) {
            let fill = o[index]?.fill != b[index]?.fill ? o[index]?.fill : t[index]?.fill
            let border = o[index]?.border != b[index]?.border ? o[index]?.border : t[index]?.border
            if fill != nil || border != nil { result[index] = Self(fill: fill, border: border) }
        }
        return result.isEmpty ? nil : result
    }
}

/// Génération du format des carnets. Un appareil resté sur une version plus ancienne (ex. le Mac, mis à jour à part)
/// ne doit jamais réécrire un carnet d'une version plus récente : il effacerait ce qu'il ne connaît pas (les cadres
/// du mode cours, par exemple). Il l'ouvre en lecture seule et demande la mise à jour.
enum NotebookFormat {
    /// 1 : jusqu'à la v1.0.147 (sans numéro). 2 : pages à cadres du mode cours (modèle, cadre de chaque diapo). 3 : plans d'image, police de texte libre et lasso par carnet.
    // 4 : préférences par carnet et par bloc de notes, que les anciens clients ne doivent pas effacer.
    // 5 : choix typographiques propres au carnet, protégés des clients antérieurs.
    static let current = 5

    static func canWrite(stored: Int?, app: Int = current) -> Bool { (stored ?? 1) <= app }
}

/// Nouvelle page : par défaut, elle ressemble à la page d'avant (papier, teinte, orientation, marge clavier,
/// cadres du mode cours). Après une couverture, une page de PDF ou s'il n'y a rien avant : réglages du carnet.
/// `L` : le modèle de page à cadres (copié tel quel).
enum NewPageRule {
    struct Look<L: Equatable>: Equatable {
        var paper: String?
        var tone: String?
        var landscape: Bool
        var keyboardMargin: CGFloat? = nil
        var lecture: L? = nil
        var isCover = false
        var isPDF = false
    }

    static func next<L: Equatable>(after previous: Look<L>?, notebook: Look<L>, lectureActive: Bool = true) -> Look<L> {
        guard let p = previous, !p.isCover, !p.isPDF else {
            return Look(paper: notebook.paper, tone: nil, landscape: notebook.landscape)
        }
        return Look(paper: p.paper ?? notebook.paper, tone: p.tone, landscape: p.landscape,
                    keyboardMargin: p.keyboardMargin, lecture: lectureActive ? p.lecture : nil)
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

/// Traversée d'une case par un segment de balayage, même entre deux événements espacés.
enum SweepMath {
    static func crosses(_ rect: CGRect, from a: CGPoint, to b: CGPoint) -> Bool {
        guard !rect.isNull, !rect.isEmpty, [a.x, a.y, b.x, b.y].allSatisfy({ $0.isFinite }) else { return false }
        var lo: CGFloat = 0, hi: CGFloat = 1
        let axes: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (a.x, b.x - a.x, rect.minX, rect.maxX),
            (a.y, b.y - a.y, rect.minY, rect.maxY)
        ]
        for (start, delta, minimum, maximum) in axes {
            if abs(delta) < 0.000001 {
                if start < minimum || start > maximum { return false }
            } else {
                let t1 = (minimum - start) / delta, t2 = (maximum - start) / delta
                lo = max(lo, min(t1, t2)); hi = min(hi, max(t1, t2))
                if lo > hi { return false }
            }
        }
        return true
    }
}

/// Remonter les parents par UUID en tolérant les cycles ou un parent absent.
enum FolderHierarchy {
    /// Refuse le déplacement vers soi-même, un descendant ou une chaîne déjà cyclique.
    static func canMove(_ id: UUID, to target: UUID?, parent: (UUID) -> UUID?) -> Bool {
        var current = target
        var visited: Set<UUID> = [id]
        while let node = current {
            guard visited.insert(node).inserted else { return false }
            current = parent(node)
        }
        return true
    }

    static func hasAncestor(_ start: UUID?, parent: (UUID) -> UUID?, matches: (UUID) -> Bool) -> Bool {
        var current = start
        var visited = Set<UUID>()
        while let id = current, visited.insert(id).inserted {
            if matches(id) { return true }
            current = parent(id)
        }
        return false
    }
}
