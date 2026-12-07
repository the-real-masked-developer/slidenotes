import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Pages (volet)

    /// Nouvelle page avant `id` : elle ressemble à la page d'avant (sinon à `id` en tête de carnet).
    func addPage(before id: UUID) {
        saveNow()
        let ref = indexOfPage(id).flatMap { $0 > 0 ? pageIDs[$0 - 1] : nil } ?? id
        guard let new = store.addPage(to: docID, like: ref, before: id) else { return }
        didAddPage(new)
    }

    /// Nouvelle page après `id`, comme elle (papier, teinte, orientation, cadres du mode cours).
    func addPage(after id: UUID) {
        saveNow()
        guard let new = store.addPage(to: docID, like: id, after: id) else { return }
        didAddPage(new)
    }

    /// « Comme cette page » : une page identique à celle affichée, juste après.
    func addPageLikeCurrent() {
        guard let id = currentPageID else { addPageAtEnd(); return }
        addPage(after: id)
    }

    /// Mode cours actif : une page à cadres (modèle du carnet) juste après la page affichée.
    func addLecturePageHere() {
        guard let template = lectureTemplate else { return }
        saveNow()
        guard let new = store.addLecturePage(to: docID, after: currentPageID ?? pageIDs.last, template: template,
                                             paper: lecturePaper) else { return }
        didAddPage(new)
    }

    /// Le mode est actif indépendamment des anciennes pages à cadres.
    var hasLectureMode: Bool { lectureTemplate != nil }

    func didAddPage(_ id: UUID) {
        reload()
        if let i = indexOfPage(id) { scrollTo(i) }
        if slide(id)?.isKeyboard == true { startTyping(on: id) }
    }

    func setBookmark(_ on: Bool, page id: UUID) {
        saveNow()
        store.setBookmark(on, page: id, in: docID)
    }

    func copyPage(_ id: UUID) {
        saveNow()
        Self.pageClipboard = (docID, id)
        toast = "Page copiée"
    }

    func pastePage(after id: UUID) {
        guard let clip = Self.pageClipboard else { return }
        saveNow()
        guard let new = store.copyPage(clip.page, from: clip.doc, to: docID, after: id) else { return }
        reload()
        if let i = indexOfPage(new) { scrollTo(i) }
        toast = "Page collée"
    }

    /// Déplace des pages vers un autre carnet (copiées là-bas, puis retirées d'ici).
    func movePages(_ ids: [UUID], toDocument other: UUID) {
        saveNow()
        var moved: [UUID] = []
        for id in ids where store.copyPage(id, from: docID, to: other) != nil { moved.append(id) }
        if !moved.isEmpty { store.deleteSlides(moved, in: docID) }
        reload()
        toast = moved.count == ids.count ? "Page\(moved.count > 1 ? "s" : "") déplacée\(moved.count > 1 ? "s" : "")" : "Certaines pages n'ont pas pu être déplacées"
    }

    /// Efface tout le contenu d'une page (le papier reste).
    func clearPage(_ id: UUID) {
        saveNow()
        inks[id] = PKDrawing()
        textBoxes[id] = []
        pageImages[id] = []
        pagePhotos[id] = []
        tableDrafts[id] = nil
        richCache[id] = NSAttributedString()
        richDirty.remove(id)
        drawingRevision += 1
        commit()
        saveNow()
        store.clearPage(id, in: docID)
        reload()
    }

}
