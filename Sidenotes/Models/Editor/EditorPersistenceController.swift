import SwiftUI
import PencilKit
import Observation

/// Préparation et confirmation de sauvegarde. Le stockage reste l'autorité
/// pour la réussite de l'écriture ; les empreintes ne changent qu'après confirmation.
@MainActor
final class EditorPersistenceController {
    private var batch = SaveBatch()
    private var savedInkPrint: [UUID: Int] = [:]

    struct Overlay {
        let pageID: UUID
        let boxes: [TextBox]
        let images: [PageImage]
        let photos: [SlidePhoto]
    }

    struct Prepared {
        let notes: [UUID: PageNotes]
        fileprivate let inkPrints: [UUID: Int]
    }

    var isDirty: Bool { batch.isDirty }
    func record(at time: TimeInterval) { batch.record(at: time) }
    func invalidateBaseline() { savedInkPrint.removeAll() }

    func prepare(pages: [UUID], drawings: [UUID: PKDrawing], boxes: [UUID: [TextBox]],
                 images: [UUID: [PageImage]], photos: [UUID: [SlidePhoto]],
                 selection: Overlay?) -> Prepared {
        var notes: [UUID: PageNotes] = [:]
        var prints: [UUID: Int] = [:]
        notes.reserveCapacity(pages.count)
        prints.reserveCapacity(pages.count)
        for id in pages {
            var b = boxes[id] ?? [], i = images[id] ?? [], p = photos[id] ?? []
            if let selection, selection.pageID == id {
                b += selection.boxes
                i += selection.images
                p += selection.photos
            }
            let drawing = drawings[id] ?? PKDrawing()
            let fingerprint = EditorInkFingerprint.compute(drawing)
            notes[id] = PageNotes(drawing: drawing, boxes: b, images: i, photos: p,
                                  inkDirty: savedInkPrint[id] != fingerprint)
            prints[id] = fingerprint
        }
        return Prepared(notes: notes, inkPrints: prints)
    }

    func confirm(_ prepared: Prepared) {
        savedInkPrint = prepared.inkPrints
        batch.markSaved()
    }
    /// La confirmation appartient à la persistance, pas au coordinateur.
    /// Les ports sont synchrones : aucun état intermédiaire n'est exposé.
    func write(_ prepared: Prepared, save: ([UUID: PageNotes]) -> Set<UUID>,
               hasPendingWrites: () -> Bool) -> (merged: Set<UUID>, confirmed: Bool) {
        let merged = save(prepared.notes)
        guard !hasPendingWrites() else { return (merged, false) }
        confirm(prepared)
        return (merged, true)
    }

}
