import SwiftUI
import PencilKit
import Observation

/// Préparation et confirmation de sauvegarde. Le stockage reste l'autorité
/// pour la réussite de l'écriture ; les empreintes ne changent qu'après confirmation.
@MainActor
final class EditorPersistenceController {
    private var batch = SaveBatch()
    private var savedInkPrint: [UUID: Int] = [:]

    struct Prepared {
        let notes: [UUID: PageNotes]
        fileprivate let inkPrints: [UUID: Int]
    }

    var isDirty: Bool { batch.isDirty }
    func record(at time: TimeInterval) { batch.record(at: time) }
    func invalidateBaseline() { savedInkPrint.removeAll() }

    func prepare(pages: [UUID], drawings: [UUID: PKDrawing], boxes: [UUID: [TextBox]],
                 images: [UUID: [PageImage]], photos: [UUID: [SlidePhoto]],
                 selection: EditorSelection?) -> Prepared {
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
            let fingerprint = EditorInkController.fingerprint(drawing)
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
}
