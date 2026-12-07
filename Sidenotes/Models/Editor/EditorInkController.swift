import SwiftUI
import PencilKit
import Observation

/// Source unique des dessins et révisions. Ne connaît ni les vues, ni le stockage.
@MainActor @Observable
final class EditorInkController {
    private(set) var drawings: [UUID: PKDrawing] = [:]
    var drawingRevision = 0
    var inkVersion = 0
    @ObservationIgnored var onMutation: ((UUID?) -> Void)?

    func replaceAll(_ values: [UUID: PKDrawing]) {
        drawings = values
        onMutation?(nil)
    }

    func record(_ drawing: PKDrawing, page: UUID) {
        drawings[page] = drawing
        onMutation?(page)
        inkVersion += 1
    }

    /// Ne copie le dictionnaire que lorsqu'une sélection contient de l'encre.
    func snapshot(including strokes: [PKStroke] = [], page: UUID? = nil) -> [UUID: PKDrawing] {
        guard let page, !strokes.isEmpty else { return drawings }
        var result = drawings
        result[page, default: PKDrawing()].strokes.append(contentsOf: strokes)
        return result
    }

    static func fingerprint(_ drawing: PKDrawing) -> Int { EditorInkFingerprint.compute(drawing) }
    func reload(pages: [UUID], retaining previous: Set<UUID>, load: (UUID) -> PKDrawing) {
        var fresh: [UUID: PKDrawing] = [:]
        fresh.reserveCapacity(pages.count)
        for id in pages {
            fresh[id] = previous.contains(id) ? (drawings[id] ?? PKDrawing()) : load(id)
        }
        drawings = fresh
        onMutation?(nil)
        drawingRevision += 1
    }

}
