import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Annuler / rétablir

    func resetHistory() {
        for id in pageIDs where slide(id)?.isKeyboard == true { _ = richText(id) }
        history.reset(to: captureSnapshot())
    }

    func commit() {
        // Rien n'a changé depuis le dernier pas : pas de pas d'historique vide (sinon « Annuler » semble ne rien faire).
        history.recordIfChanged(matches: { isSameAsCurrent($0) }, snapshot: { captureSnapshot() })
        // Même sans pas d'historique, la persistance doit être demandée.
        scheduleSave()
    }

    private func captureSnapshot() -> Snapshot {
        Snapshot(inks: inks, rich: richCache, boxes: textBoxes, images: pageImages, photos: pagePhotos,
                 tables: Dictionary(uniqueKeysWithValues: pageIDs.map { ($0, tables($0)) }), margins: snapshotMargins)
    }

    private func isSameAsCurrent(_ current: Snapshot) -> Bool {
        current.matches(pages: pageIDs, inks: inks, rich: richCache, boxes: textBoxes, images: pageImages,
                        photos: pagePhotos, tables: { tables($0) }, margin: { explicitPageMargin($0) })
    }

    func undo() {
        flushPendingRichEdit?()
        if richState.cancelCommit() { typingPending = false; commit() }   // frappe en cours
        finalizeSelection()
        guard let prev = history.undo() else { return }
        apply(prev)
    }

    func redo() {
        finalizeSelection()
        guard let next = history.redo() else { return }
        apply(next)
    }

    func apply(_ s: Snapshot) {
        inks = s.inks
        // Texte clavier : on remet les pages qui ont changé, et on les réenregistre.
        for id in pageIDs where slide(id)?.isKeyboard == true {
            if explicitPageMargin(id) != s.margins[id] { marginDrafts.updateValue(s.margins[id], forKey: id) }
            let t = s.rich[id] ?? NSAttributedString()
            if !(richCache[id]?.isEqual(to: t) ?? false) { storeRich(id, t) }
        }
        richVersion += 1
        richReloadToken += 1
        scheduleRichSave()
        textBoxes = s.boxes
        pageImages = s.images
        pagePhotos = s.photos
        for id in pageIDs where tables(id) != (s.tables[id] ?? []) { setTables(s.tables[id] ?? [], on: id) }
        selectedBoxID = nil
        drawingRevision += 1
        invalidateThumbnails()
        scheduleSave()
    }

}
