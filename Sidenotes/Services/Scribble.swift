import PencilKit
import UIKit

/// « Gribouiller pour effacer » : un trait en zigzag serré tracé par-dessus de l'encre l'efface
/// (le gribouillage lui-même n'est pas gardé). Un zigzag sur une zone vide reste un trait normal.
enum Scribble {
    /// Est-ce un gribouillage ? Beaucoup d'allers-retours rapprochés dans une petite zone.
    static func isScribble(_ stroke: PKStroke) -> Bool {
        let pts = stroke.path.map { $0.location.applying(stroke.transform) }
        guard pts.count >= 12 else { return false }
        let b = stroke.renderBounds
        let along = b.width >= b.height              // axe principal du va-et-vient
        var reversals = 0
        var direction: CGFloat = 0
        var anchor = along ? pts[0].x : pts[0].y
        var length: CGFloat = 0
        for (a, c) in zip(pts, pts.dropFirst()) {
            length += hypot(c.x - a.x, c.y - a.y)
            let v = along ? c.x : c.y
            let delta = v - anchor
            if abs(delta) > max(4, (along ? b.width : b.height) * 0.12) {
                let d: CGFloat = delta > 0 ? 1 : -1
                if direction != 0 && d != direction { reversals += 1 }
                direction = d
                anchor = v
            }
        }
        let span = max(b.width, b.height)
        return reversals >= 5 && length > span * 3.5
    }

    /// Nouveau dessin sans le gribouillage et sans les traits qu'il recouvre, ou `nil` s'il ne recouvre rien.
    static func erase(with scribble: PKStroke, in drawing: PKDrawing) -> PKDrawing? {
        guard isScribble(scribble) else { return nil }
        let zone = scribble.renderBounds.insetBy(dx: -3, dy: -3)
        var kept: [PKStroke] = []
        var removed = 0
        for s in drawing.strokes {
            let pts = s.path.map { $0.location.applying(s.transform) }
            let inside = pts.filter { zone.contains($0) }.count
            // Effacé si l'essentiel du trait est sous le gribouillage.
            if !pts.isEmpty && Double(inside) / Double(pts.count) >= 0.6 { removed += 1 } else { kept.append(s) }
        }
        guard removed > 0 else { return nil }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return PKDrawing(strokes: kept)
    }
}
