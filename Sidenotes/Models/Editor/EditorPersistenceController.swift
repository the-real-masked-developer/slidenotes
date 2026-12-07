import SwiftUI
import PencilKit
import Observation

/// Référence des dernières pages confirmées ; aucune empreinte approximative
/// ne peut empêcher une écriture. Les dessins restent des valeurs PencilKit.
@MainActor
final class EditorPersistenceController {
    private var batch = SaveBatch()
    private var saved: [UUID: PageNotes] = [:]
    private var mutations = PageMutationJournal()

    struct Overlay {
        let pageID: UUID
        let boxes: [TextBox]
        let images: [PageImage]
        let photos: [SlidePhoto]
    }

    struct Prepared {
        let notes: [UUID: PageNotes]
        fileprivate let activePages: Set<UUID>?
        fileprivate let mutationTicket: PageMutationJournal.Ticket
        let inspectedPages: Int
    }

    var isDirty: Bool { batch.isDirty }
    func record(at time: TimeInterval) { batch.record(at: time) }
    func invalidateBaseline() { saved.removeAll(); mutations.invalidate() }
    func markChanged(_ page: UUID) { mutations.mark(page) }
    func markAllChanged() { mutations.invalidate() }

    /// Les objets passent encore par les dictionnaires historiques. Localiser la mutation à
    /// cette frontière (hors du chemin du stylo), sans conserver de deuxième état.
    func markChanges<Value: Equatable>(before: [UUID: Value], after: [UUID: Value]) {
        guard !mutations.needsFullScan else { mutations.invalidate(); return }
        for (page, value) in before where after[page] != value { mutations.mark(page) }
        for page in after.keys where before[page] == nil { mutations.mark(page) }
    }

    /// En cas de panne ou de reprise, onlyChanged=false conserve le chemin
    /// complet et fournit notamment les pages avec une écriture d'encre en attente.
    func prepare(pages: [UUID], drawings: [UUID: PKDrawing], boxes: [UUID: [TextBox]],
                 images: [UUID: [PageImage]], photos: [UUID: [SlidePhoto]],
                 selection: Overlay?, onlyChanged: Bool = false, useJournal: Bool = false) -> Prepared {
        let ticket = mutations.capture()
        let candidates = useJournal && onlyChanged && selection == nil ? ticket.pages : nil
        // Un UUID inconnu signale une modification structurelle : vérifier toutes les pages.
        let targeted = candidates.flatMap { ids in ids.allSatisfy { saved[$0] != nil } ? ids : nil }
        let inspected = targeted.map { Array($0) } ?? pages
        var notes: [UUID: PageNotes] = [:]
        for id in inspected {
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
        return Prepared(notes: notes, activePages: targeted == nil ? Set(pages) : nil,
                        mutationTicket: ticket, inspectedPages: inspected.count)
    }

    func isCurrent(_ prepared: Prepared) -> Bool {
        prepared.mutationTicket.revision == mutations.capture().revision
    }

    func confirm(_ prepared: Prepared) {
        // Un résultat ancien ne peut pas devenir la référence d'une version plus
        // récente. Réconciliation complète si une mutation a traversé le ticket.
        guard mutations.confirm(prepared.mutationTicket) else {
            invalidateBaseline()
            return
        }
        if let active = prepared.activePages {
            for id in Array(saved.keys) where !active.contains(id) { saved[id] = nil }
        }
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
