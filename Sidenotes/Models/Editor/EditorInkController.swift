import SwiftUI
import PencilKit
import Observation

/// Source unique des dessins et révisions. Ne connaît ni les vues, ni le stockage.
@MainActor @Observable
final class EditorInkController {
    @ObservationIgnored private var drawingStorage: [UUID: PKDrawing] = [:]
    @ObservationIgnored private let revisions = PageObservationRevisions()
    var drawings: [UUID: PKDrawing] { _ = revisions.allVersion; return drawingStorage }
    func drawing(on page: UUID) -> PKDrawing? {
        _ = revisions.key(for: page)
        return drawingStorage[page]
    }
    func pageRevision(_ page: UUID) -> String { revisions.key(for: page) }

    /// Modification connue, y compris suppression du dernier trait.
    func set(_ drawing: PKDrawing?, on page: UUID) {
        drawingStorage[page] = drawing
        revisions.invalidate(page)
        onMutation?(page)
    }
    var drawingRevision = 0
    var inkVersion = 0
    @ObservationIgnored var onMutation: ((UUID?) -> Void)?

    func replaceAll(_ values: [UUID: PKDrawing]) {
        let changed = Set(drawingStorage.keys).union(values.keys).filter { id in
            switch (drawingStorage[id], values[id]) {
            case let (a?, b?): return !EditorInkEquality.same(a, b)
            case (nil, nil): return false
            default: return true
            }
        }
        drawingStorage = values
        for id in changed { revisions.invalidate(id); onMutation?(id) }
        // Les remplacements globaux gardent le comportement de persistance conservateur.
        onMutation?(nil)
    }

    func record(_ drawing: PKDrawing, page: UUID) {
        set(drawing, on: page)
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
        if previous.isEmpty {
            drawingStorage = fresh
            revisions.invalidateAll()
            onMutation?(nil)
        } else {
            replaceAll(fresh)
        }
        revisions.retainPages(Set(pages))
        drawingRevision += 1
    }

}
