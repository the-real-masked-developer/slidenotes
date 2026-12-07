import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Enregistrement

    func scheduleSave() {
        guard !inkReadBlocked else { return }
        persistence.record(at: ProcessInfo.processInfo.systemUptime)
        BackupManager.shared.scheduleEditor(docID) { [weak self] in
            guard let self else { return true }
            guard !self.inkReadBlocked, self.inkGestureActive?() != true, !self.objectDragging else { return false }
            self.flushPendingRichEdit?()
            return await self.saveNowOffMain()
        }
    }

    func flushForSceneChange() {
        guard !inkReadBlocked else { return }
        flushPendingRichEdit?()
        if persistence.isDirty || !richDirty.isEmpty || !marginDrafts.isEmpty ||
            !tableDrafts.isEmpty || store.hasPendingWrites(for: docID) {
            saveNow()
        }
        BackupManager.shared.requestImmediate(docID)
    }

    func saveManually() async {
        guard !inkReadBlocked else {
            toast = "Encre indisponible : sauvegarde non créée."
            return
        }
        flushPendingRichEdit?()
        guard await saveNowOffMain(), !store.hasPendingWrites(for: docID) else {
            toast = "Enregistrement en attente : sauvegarde non créée."
            return
        }
        let manager = BackupManager.shared
        let ok = await manager.backupManually(docID)
        toast = ok ? "Carnet sauvegardé" : (manager.lastError ?? "Sauvegarde impossible.")
    }

    func runRemotePolling(isActive: () -> Bool) async {
        await syncSession.run(waitingForCapture: { waitingCapture != nil },
                              lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled },
                              isActive: isActive, poll: { await pollRemoteOffMain(isActive: isActive) })
    }

    func pollRemote() {
        guard !inkReadBlocked else { return }
        let busy = selection != nil || selectedBoxID != nil || activeRichPage != nil || inkGestureActive?() == true
        if syncSession.poll(now: .now, busy: busy, announce: { store.announcePresence(docID) },
                            peers: { store.othersEditing(docID) }, hasChanges: { store.hasRemoteChanges(docID) }) {
            integrateRemote()
        }
    }

    /// Les consultations répétitives de présence, dates et conflits sont hors
    /// acteur principal. Le modèle et les fusions ne traversent pas la suspension.
    private func pollRemoteOffMain(isActive: () -> Bool) async {
        guard !inkReadBlocked else { return }
        let root = store.root
        let seen = store.bases[docID]?.seen
        let busy = selection != nil || selectedBoxID != nil || activeRichPage != nil || inkGestureActive?() == true
        let probe = try? await StorageIOWorker.probe(notebook: store.folder(docID), seen: seen, inspectPages: !busy)
        guard !Task.isCancelled, isActive(), root == store.root, !inkReadBlocked,
              document != nil else { return }
        guard let probe else { pollRemote(); return }
        let busyNow = selection != nil || selectedBoxID != nil || activeRichPage != nil || inkGestureActive?() == true
        if syncSession.poll(now: .now, busy: busyNow, announce: { store.announcePresence(docID) },
                            peers: { probe.peers }, hasChanges: {
            // Si une écriture locale est intervenue pendant la lecture, le
            // résultat n'est plus une preuve que le carnet n'a pas changé.
            guard probe.requiresReconciliation || seen != store.bases[docID]?.seen else { return false }
            return store.hasRemoteChanges(docID)
        }) { integrateRemote() }
    }

    private func integrateRemote() {
        saveNow(reloadOnMerge: false)                     // nos changements d'abord (fusionnés si besoin)
        guard !store.hasPendingWrites(for: docID), !inkReadBlocked else { return }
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
        suspendEditorObservations()
    }

    /// La sauvegarde planifiée ou manuelle peut suspendre le coordinateur
    /// sans suspendre le Pencil. Les commandes historiques restent explicites.
    func saveNowOffMain() async -> Bool {
        guard !inkReadBlocked, !store.newerFormat.contains(docID) else { return false }
        if inkGestureActive?() == true || objectDragging || store.activeInkWrite != nil {
            scheduleSave()
            return false
        }
        if selection != nil || store.hasPendingWrites(for: docID) {
            saveNow()
            return !inkReadBlocked && !store.hasPendingWrites(for: docID)
        }
        let prepared = persistence.prepare(pages: pageIDs, drawings: inks, boxes: textBoxes,
                                           images: pageImages, photos: pagePhotos, selection: nil,
                                           onlyChanged: true, useJournal: true)
        let richTicket = richState.saveGeneration
        let changes = richState.encodedChanges(activePages: pageIDs)
        let margins = marginDrafts, tables = tableDrafts
        if prepared.notes.isEmpty && changes.isEmpty && margins.isEmpty && tables.isEmpty {
            persistence.confirm(prepared)
            BackupManager.shared.editorSaved(docID)
            return true
        }
        let result = await store.saveInkOffMain(docID, notes: prepared.notes, rich: changes,
                                               margins: margins, tables: tables)
        // Un trait, un undo ou une commande pendant l'attente invalide le ticket.
        guard persistence.isCurrent(prepared), !inkReadBlocked,
              inkGestureActive?() != true, !objectDragging, selection == nil else {
            scheduleSave()
            return false
        }
        switch result {
        case .committed:
            guard !store.hasPendingWrites(for: docID) else { scheduleSave(); return false }
            persistence.confirm(prepared)
            if richState.saveGeneration == richTicket { richState.markFlushed() }
            for (id, value) in tables where tableDrafts[id] == value { tableDrafts[id] = nil }
            guard richDirty.isEmpty, marginDrafts.isEmpty, tableDrafts.isEmpty else {
                scheduleSave(); return false
            }
            BackupManager.shared.editorSaved(docID)
            return true
        case .fallback:
            saveNow()
            return !inkReadBlocked && !store.hasPendingWrites(for: docID)
        case .retry:
            scheduleSave()
            return false
        }
    }

    func saveNow() { saveNow(reloadOnMerge: true) }

    static func inkPrint(_ drawing: PKDrawing) -> Int { EditorInkController.fingerprint(drawing) }

    func saveNow(reloadOnMerge: Bool) {
        guard !inkReadBlocked else { return }
        // Un tableau soulevé ne doit jamais être enregistré comme supprimé.
        if directDragPreview != nil, selection?.tables.isEmpty == false { finishDirectMediaDrag(cancelled: true) }
        flushRichText()
        if !tableDrafts.isEmpty {
            tableSaveTask?.cancel()
            for (page, list) in tableDrafts { store.setTables(list, page: page, in: docID) }
            tableDrafts = [:]
        }
        let overlay = selection.map {
            EditorPersistenceController.Overlay(pageID: $0.pageID, boxes: $0.boxes, images: $0.images, photos: $0.photos)
        }
        let prepared = persistence.prepare(pages: pageIDs, drawings: splitDrawing(), boxes: textBoxes,
                                           images: pageImages, photos: pagePhotos, selection: overlay,
                                           onlyChanged: !store.hasPendingWrites(for: docID), useJournal: true)
        let result = persistence.write(prepared, save: { store.saveNotes(docID, $0) },
                                       hasPendingWrites: { inkReadBlocked || store.hasPendingWrites(for: docID) })
        if !result.confirmed {
            // Les données et les empreintes antérieures restent disponibles.
            // Pas de boucle de réessai agressive en cas de stockage indisponible.
            scheduleSave()
        } else {
            BackupManager.shared.editorSaved(docID)
        }
        // L'encre d'une page a été fusionnée avec l'autre appareil : on affiche le résultat.
        if reloadOnMerge, !result.merged.isEmpty, selection == nil {
            store.refresh(docID)
            reload(keepInk: false)
            toast = "Fusionné avec l'autre appareil"
        }
    }

}
