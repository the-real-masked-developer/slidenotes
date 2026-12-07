import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Enregistrement

    func scheduleSave() {
        persistence.record(at: ProcessInfo.processInfo.systemUptime)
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
        if persistence.isDirty || !richDirty.isEmpty || !marginDrafts.isEmpty ||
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
        let busy = selection != nil || selectedBoxID != nil || activeRichPage != nil || inkGestureActive?() == true
        if syncSession.poll(now: .now, busy: busy, announce: { store.announcePresence(docID) },
                            peers: { store.othersEditing(docID) }, hasChanges: { store.hasRemoteChanges(docID) }) {
            integrateRemote()
        }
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

    static func inkPrint(_ drawing: PKDrawing) -> Int { EditorInkController.fingerprint(drawing) }

    func saveNow(reloadOnMerge: Bool) {
        // Un tableau soulevé ne doit jamais être enregistré comme supprimé.
        if directDragPreview != nil, selection?.tables.isEmpty == false { finishDirectMediaDrag(cancelled: true) }
        flushRichText()
        if !tableDrafts.isEmpty {
            tableSaveTask?.cancel()
            for (page, list) in tableDrafts { store.setTables(list, page: page, in: docID) }
            tableDrafts = [:]
        }
        let prepared = persistence.prepare(pages: pageIDs, drawings: splitDrawing(), boxes: textBoxes,
                                           images: pageImages, photos: pagePhotos, selection: selection)
        let merged = store.saveNotes(docID, prepared.notes)
        if store.hasPendingWrites(for: docID) {
            // Les données et les empreintes antérieures restent disponibles.
            // Pas de boucle de réessai agressive en cas de stockage indisponible.
            scheduleSave()
        } else {
            persistence.confirm(prepared)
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
