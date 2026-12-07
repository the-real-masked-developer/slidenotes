import SwiftUI
import PencilKit
import Observation

/// Source unique des dessins et révisions. Ne connaît ni les vues, ni le stockage.
@MainActor @Observable
final class EditorInkController {
    private(set) var drawings: [UUID: PKDrawing] = [:]
    var drawingRevision = 0
    var inkVersion = 0

    func replaceAll(_ values: [UUID: PKDrawing]) { drawings = values }

    func record(_ drawing: PKDrawing, page: UUID) {
        drawings[page] = drawing
        inkVersion += 1
    }

    /// Ne copie le dictionnaire que lorsqu'une sélection contient de l'encre.
    func snapshot(including strokes: [PKStroke] = [], page: UUID? = nil) -> [UUID: PKDrawing] {
        guard let page, !strokes.isEmpty else { return drawings }
        var result = drawings
        result[page, default: PKDrawing()].strokes.append(contentsOf: strokes)
        return result
    }

    /// Empreinte rapide d'un dessin : nombre de traits, positions, couleurs, nombre de points.
    static func fingerprint(_ d: PKDrawing) -> Int {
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
