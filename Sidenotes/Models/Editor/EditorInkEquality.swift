import PencilKit

/// Comparaison du contenu et non de l'identité d'un dessin PencilKit.
/// Deux dessins sans trait représentent toujours la même page vierge.
/// Pour les dessins non vides, le chemin rapide précède la comparaison
/// des octets complets ; jamais d'empreinte approximative pour ignorer un changement.
enum EditorInkEquality {
    static func same(_ a: PKDrawing, _ b: PKDrawing) -> Bool {
        let count = a.strokes.count
        guard count == b.strokes.count else { return false }
        if count == 0 { return true }
        if a == b { return true }
        guard a.bounds == b.bounds else { return false }
        return a.dataRepresentation() == b.dataRepresentation()
    }
}
