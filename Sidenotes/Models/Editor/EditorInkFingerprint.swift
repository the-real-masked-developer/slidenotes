import PencilKit

/// Calcul partagé, indépendant de tout état de contrôleur.
@MainActor
enum EditorInkFingerprint {
    /// Empreinte rapide d'un dessin : nombre de traits, positions, couleurs, nombre de points.
    static func compute(_ d: PKDrawing) -> Int {
        var h = Hasher()
        h.combine(d.strokes.count)
        for s in d.strokes {
            let b = s.renderBounds
            h.combine(b.minX); h.combine(b.minY); h.combine(b.width); h.combine(b.height)
            h.combine(s.path.count)
            h.combine(s.ink.color.hashValue)
            h.combine(s.ink.inkType.rawValue)
            InkMask.hash(s, into: &h)
        }
        return h.finalize()
    }

}
