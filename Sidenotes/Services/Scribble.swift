import PencilKit
import UIKit

/// « Gribouiller pour effacer » : un trait en zigzag serré tracé par-dessus de l'encre l'efface
/// (le gribouillage lui-même n'est pas gardé). Un zigzag sur une zone vide reste un trait normal.
enum Scribble {
    /// Activé dans les options du stylo (« Gribouiller pour effacer »).
    static var enabled: Bool { UserDefaults.standard.object(forKey: "ink.scribbleErase") as? Bool ?? true }

    /// Est-ce un gribouillage ? Un vrai va-et-vient serré : au moins 4 allers-retours qui balaient chacun
    /// presque toute la zone. L'écriture (même liée, même rapide : « m », « w », boucles) n'en fait jamais autant
    /// sur toute sa largeur, elle avance.
    static func isScribble(_ stroke: PKStroke) -> Bool {
        let pts = stroke.path.map { $0.location.applying(stroke.transform) }
        guard pts.count >= 16 else { return false }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
        let along = w >= h                           // axe principal du va-et-vient
        let span = max(w, h), cross = min(w, h)
        guard span > 6 else { return false }
        // Passages successifs le long de l'axe (hystérésis : on ignore les petites oscillations de l'écriture).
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
        // ≥ 8 grands balayages (4 allers-retours), trait très long pour sa taille, zone plutôt allongée.
        return full >= 8 && length > span * 6 && cross <= span * 0.9
    }

    /// Nouveau dessin sans le gribouillage et sans les traits qu'il recouvre, ou `nil` s'il ne recouvre rien.
    static func erase(with scribble: PKStroke, in drawing: PKDrawing) -> PKDrawing? {
        guard enabled, isScribble(scribble) else { return nil }
        let zone = scribble.renderBounds.insetBy(dx: -2, dy: -2)
        var kept: [PKStroke] = []
        var removed = 0
        for s in drawing.strokes {
            let pts = s.path.map { $0.location.applying(s.transform) }
            let inside = pts.filter { zone.contains($0) }.count
            // Effacé si l'essentiel du trait est sous le gribouillage.
            if !pts.isEmpty && Double(inside) / Double(pts.count) >= 0.75 { removed += 1 } else { kept.append(s) }
        }
        guard removed > 0 else { return nil }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return PKDrawing(strokes: kept)
    }
}
