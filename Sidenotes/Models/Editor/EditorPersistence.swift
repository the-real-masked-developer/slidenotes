import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Enregistrement

    func scheduleSave() {
        saveBatch.record(at: ProcessInfo.processInfo.systemUptime)
        BackupManager.shared.scheduleEditor(docID) { [weak self] in
            guard let self else { return true }
            guard self.inkGestureActive?() != true, !self.objectDragging else { return false }
            self.flushPendingRichEdit?()
            self.saveNow()
            return !self.store.hasPendingWrites(for: self.docID)
        }
    }

    func flushForSceneChange() {
        flushPendingRichEdit?()
        if saveBatch.isDirty || !richDirty.isEmpty || !marginDrafts.isEmpty ||
            !tableDrafts.isEmpty || store.hasPendingWrites(for: docID) {
            saveNow()
        }
        BackupManager.shared.requestImmediate(docID)
    }

    func saveManually() async {
        flushPendingRichEdit?()
        saveNow()
        guard !store.hasPendingWrites(for: docID) else {
            toast = "Enregistrement en attente : sauvegarde non créée."
            return
        }
        let manager = BackupManager.shared
        let ok = await manager.backupManually(docID)
        toast = ok ? "Carnet sauvegardé" : (manager.lastError ?? "Sauvegarde impossible.")
    }

    func pollRemote() {
        // La présence (« aussi ouvert sur l'iPad ») est un fichier iCloud : on ne la réécrit que toutes les 45 s.
        if Date().timeIntervalSince(lastPresence) > 45 {
            store.announcePresence(docID)
            lastPresence = Date()
        }
        let others = store.othersEditing(docID)
        if others != othersEditing { othersEditing = others }
        guard selection == nil, selectedBoxID == nil, activeRichPage == nil,
              inkGestureActive?() != true else { return }     // jamais pendant une manipulation, une saisie ou un geste d'encre
        if store.hasRemoteChanges(docID) { integrateRemote() }
    }

    private func integrateRemote() {
        saveNow(reloadOnMerge: false)                     // nos changements d'abord (fusionnés si besoin)
        let before = Set(pageIDs)
        store.refresh(docID)
        reload(keepInk: false)
        // Mode cours : une nouvelle diapo est arrivée à la fin (prise par l'autre appareil).
        if let last = pageIDs.last, !before.contains(last), !before.isEmpty {
            newSlideBanner = pageIDs.count - 1
            if let photo = pagePhotos[last]?.first { nudgeCompanion(for: photo.id) }
        }
        checkCaptureRequest()
        toast = "Mis à jour depuis \(othersEditing.first.map { "l'\($0)" } ?? "un autre appareil")"
    }

    func leave() {
        flushForSceneChange()
        store.leavePresence(docID)
    }

    func saveNow() { saveNow(reloadOnMerge: true) }

    /// Empreinte rapide d'un dessin : nombre de traits, positions, couleurs, nombre de points.
    static func inkPrint(_ d: PKDrawing) -> Int {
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

    func saveNow(reloadOnMerge: Bool) {
        // Un tableau soulevé ne doit jamais être enregistré comme supprimé.
        if directDragPreview != nil, selection?.tables.isEmpty == false { finishDirectMediaDrag(cancelled: true) }
        flushRichText()
        if !tableDrafts.isEmpty {
            tableSaveTask?.cancel()
            for (page, list) in tableDrafts { store.setTables(list, page: page, in: docID) }
            tableDrafts = [:]
        }
        let ink = splitDrawing()
        var notes: [UUID: PageNotes] = [:]
        var nextInkPrint: [UUID: Int] = [:]
        for id in pageIDs {
            var boxes = textBoxes[id] ?? []
            var images = pageImages[id] ?? []
            var photos = pagePhotos[id] ?? []
            if let sel = selection, sel.pageID == id {        // la sélection en cours est enregistrée aussi
                boxes += sel.boxes
                images += sel.images
                photos += sel.photos
            }
            // Empreinte légère de l'encre : seules les pages modifiées sont sérialisées (pas d'à-coup en écrivant).
            let drawingPage = ink[id] ?? PKDrawing()
            let print = Self.inkPrint(drawingPage)
            let dirty = savedInkPrint[id] != print
            notes[id] = PageNotes(drawing: drawingPage, boxes: boxes, images: images, photos: photos, inkDirty: dirty)
            nextInkPrint[id] = print
        }
        let merged = store.saveNotes(docID, notes)
        if store.hasPendingWrites(for: docID) {
            // Les données et les empreintes antérieures restent disponibles.
            // Pas de boucle de réessai agressive en cas de stockage indisponible.
            scheduleSave()
        } else {
            savedInkPrint = nextInkPrint
            saveBatch.markSaved()
            BackupManager.shared.editorSaved(docID)
        }
        // L'encre d'une page a été fusionnée avec l'autre appareil : on affiche le résultat.
        if reloadOnMerge, !merged.isEmpty, selection == nil {
            store.refresh(docID)
            reload(keepInk: false)
            toast = "Fusionné avec l'autre appareil"
        }
    }

}
