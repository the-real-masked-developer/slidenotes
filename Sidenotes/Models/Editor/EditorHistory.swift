import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Annuler / rétablir

    func resetHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        for id in pageIDs where slide(id)?.isKeyboard == true { _ = richText(id) }
        current = Snapshot(inks: inks, rich: richCache, boxes: textBoxes, images: pageImages, photos: pagePhotos,
                           tables: Dictionary(uniqueKeysWithValues: pageIDs.map { ($0, tables($0)) }), margins: snapshotMargins)
        historyVersion += 1
    }

    func commit() {
        // Rien n'a changé depuis le dernier pas : pas de pas d'historique vide (sinon « Annuler » semble ne rien faire).
        if isSameAsCurrent() {
            // La comparaison d'historique est approximative ; ne pas
            // supprimer une demande de persistance sur sa seule foi.
            scheduleSave()
            return
        }
        undoStack.append(current)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        let next = Snapshot(inks: inks, rich: richCache, boxes: textBoxes, images: pageImages, photos: pagePhotos,
                            tables: Dictionary(uniqueKeysWithValues: pageIDs.map { ($0, tables($0)) }), margins: snapshotMargins)
        current = next
        historyVersion += 1
        scheduleSave()
    }

    private func isSameAsCurrent() -> Bool {
        for id in pageIDs {
            guard (current.boxes[id] ?? []) == (textBoxes[id] ?? []),
                  (current.images[id] ?? []) == (pageImages[id] ?? []),
                  (current.photos[id] ?? []) == (pagePhotos[id] ?? []),
                  (current.tables[id] ?? []) == tables(id),
                  current.margins[id] == explicitPageMargin(id),
                  Self.inkPrint(current.inks[id] ?? PKDrawing()) == Self.inkPrint(inks[id] ?? PKDrawing()),
                  (current.rich[id] ?? NSAttributedString()).isEqual(to: richCache[id] ?? NSAttributedString()) else { return false }
        }
        return true
    }

    func undo() {
        flushPendingRichEdit?()
        if richCommitTask != nil { richCommitTask?.cancel(); richCommitTask = nil; typingPending = false; commit() }   // frappe en cours
        finalizeSelection()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(current)
        apply(prev)
    }

    func redo() {
        finalizeSelection()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(current)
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
        current = s
        selectedBoxID = nil
        drawingRevision += 1
        invalidateThumbnails()
        historyVersion += 1
        scheduleSave()
    }

}
