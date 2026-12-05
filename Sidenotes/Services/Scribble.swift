import PencilKit
import UIKit

/// « Gribouiller pour effacer » : un trait en zigzag serré tracé par-dessus de l'encre l'efface
/// (le gribouillage lui-même n'est pas gardé). Un zigzag sur une zone vide reste un trait normal.
enum Scribble {
    /// Activé dans les options du stylo (« Gribouiller pour effacer »).
    static var enabled: Bool { UserDefaults.standard.object(forKey: "ink.scribbleErase") as? Bool ?? true }

    /// Est-ce un gribouillage ? Un vrai va-et-vient serré : au moins 3 allers-retours qui balaient chacun
    /// presque toute la zone. L'écriture (même liée, même rapide : « m », « w », boucles) n'en fait jamais autant
    /// sur toute sa largeur, elle avance.
    static func isScribble(_ stroke: PKStroke) -> Bool {
        ScribbleShape.isZigzag(stroke.path.map { $0.location.applying(stroke.transform) })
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
            // Même règle prudente pour l'encre, les formes et les surligneurs ; la liste est complète.
            if !pts.isEmpty && Double(inside) / Double(pts.count) >= 0.75 { removed += 1 } else { kept.append(s) }
        }
        guard removed > 0 else { return nil }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return PKDrawing(strokes: kept)
    }
}
