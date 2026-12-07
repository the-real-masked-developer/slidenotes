import SwiftUI
import PencilKit
import Observation

/// Référence des dernières pages confirmées ; aucune empreinte approximative
/// ne peut empêcher une écriture. Les dessins restent des valeurs PencilKit.
@MainActor
final class EditorPersistenceController {
    private var batch = SaveBatch()
    private var saved: [UUID: PageNotes] = [:]

    struct Overlay {
        let pageID: UUID
        let boxes: [TextBox]
        let images: [PageImage]
        let photos: [SlidePhoto]
    }

    struct Prepared {
        let notes: [UUID: PageNotes]
        fileprivate let activePages: Set<UUID>
    }

    var isDirty: Bool { batch.isDirty }
    func record(at time: TimeInterval) { batch.record(at: time) }
    func invalidateBaseline() { saved.removeAll() }

    /// En cas de panne ou de reprise, onlyChanged=false conserve le chemin
    /// complet et fournit notamment les pages avec une écriture d'encre en attente.
    func prepare(pages: [UUID], drawings: [UUID: PKDrawing], boxes: [UUID: [TextBox]],
                 images: [UUID: [PageImage]], photos: [UUID: [SlidePhoto]],
                 selection: Overlay?, onlyChanged: Bool = false) -> Prepared {
        var notes: [UUID: PageNotes] = [:]
        for id in pages {
            var b = boxes[id] ?? [], i = images[id] ?? [], p = photos[id] ?? []
            if let selection, selection.pageID == id {
                b += selection.boxes
                i += selection.images
                p += selection.photos
            }
            let drawing = drawings[id] ?? PKDrawing()
            let old = saved[id]
            let inkDirty = old.map { !EditorInkEquality.same($0.drawing, drawing) } ?? true
            let changed = inkDirty || old?.boxes != b || old?.images != i || old?.photos != p
            if !onlyChanged || changed {
                notes[id] = PageNotes(drawing: drawing, boxes: b, images: i, photos: p, inkDirty: inkDirty)
            }
        }
        return Prepared(notes: notes, activePages: Set(pages))
    }

    func confirm(_ prepared: Prepared) {
        for id in Array(saved.keys) where !prepared.activePages.contains(id) { saved[id] = nil }
        for (id, note) in prepared.notes { saved[id] = note }
        batch.markSaved()
    }

    func write(_ prepared: Prepared, save: ([UUID: PageNotes]) -> Set<UUID>,
               hasPendingWrites: () -> Bool) -> (merged: Set<UUID>, confirmed: Bool) {
        // Aucun appel disque pour un lot vide sain. Ne jamais ignorer une reprise.
        let merged = prepared.notes.isEmpty && !hasPendingWrites() ? [] : save(prepared.notes)
        guard !hasPendingWrites() else { return (merged, false) }
        confirm(prepared)
        return (merged, true)
    }
}
