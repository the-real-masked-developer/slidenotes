import Foundation
import PencilKit

extension LibraryStore {
    struct ActiveInkWrite {
        let token: UUID
        let docID: UUID
        let root: URL
        let page: StoredPage
        let meta: StoredNotebook
        let drawing: PKDrawing
        let job: StorageWriteJob<AsyncInkCommitPlan.Receipt>
    }

    enum AsyncSaveResult { case committed, fallback, retry }

    /// Chemin courant : un seul dessin modifié, sans mutation de structure
    /// ni d'objets. Les autres commandes gardent le comportement de sécurité.
    func saveInkOffMain(_ docID: UUID, notes: [UUID: PageNotes]) async -> AsyncSaveResult {
        guard activeInkWrite == nil, !hasPendingWrites(for: docID), !hasInkReadIssue(for: docID),
              !newerFormat.contains(docID), notes.count == 1, let (id, note) = notes.first,
              note.inkDirty, let i = index(docID),
              let j = scopedPagePositions([id], in: i)?.first,
              let base = bases[docID], base.deleted.isEmpty, !base.meta.rev.isEmpty,
              base.meta.slides == nil, let old = base.pages[id],
              base.meta.pageOrder == documents[i].slides.map(\.id),
              documents[i].deletedAt == nil else { return .fallback }
        let slide = documents[i].slides[j]
        guard slide == old.slide, slide.textBoxes == note.boxes,
              slide.photos == note.photos, slide.images == note.images else { return .fallback }
        let bytes = note.drawing.dataRepresentation()
        let digest = InkRevisionStore.digest(bytes)
        let hash = note.drawing.strokes.isEmpty ? "" : String(digest.prefix(24))
        guard hash != old.inkHash || (old.inkSnapshotHash != nil && old.inkSnapshotHash != digest) else { return .fallback }
        let now = Date.now
        var page = StoredPage(slide: slide, inkHash: hash, rev: SyncIO.newRev(), device: SyncIO.deviceID, modified: now)
        page.inkSnapshotHash = digest
        var meta = base.meta
        meta.rev = SyncIO.newRev()
        meta.device = SyncIO.deviceID
        meta.updatedAt = now
        guard let pageJSON = try? JSONEncoder().encode(page),
              let metaJSON = try? JSONEncoder().encode(meta) else { return .fallback }
        let capturedRoot = root
        let plan = AsyncInkCommitPlan(notebook: folder(docID), page: id,
            basePageRevision: old.rev, baseMetaRevision: base.meta.rev, baseInkHash: old.inkHash,
            baseSnapshotHash: old.inkSnapshotHash, ink: bytes, pageJSON: pageJSON, metaJSON: metaJSON)
        let token = UUID()
        let job = StorageIOWorker.submit { plan.run() }
        activeInkWrite = ActiveInkWrite(token: token, docID: docID, root: capturedRoot,
            page: page, meta: meta, drawing: note.drawing, job: job)
        let receipt = await job.value()
        guard activeInkWrite?.token == token else { return .fallback }
        return settleInkWrite(receipt)
    }

    /// Barrière pour les commandes synchrones déjà existantes. Aucun appel de
    /// retour vers MainActor depuis le worker, donc pas de cycle de dépendance.
    func finishAsyncInkWrite() {
        guard let active = activeInkWrite else { return }
        _ = settleInkWrite(active.job.wait())
    }

    @discardableResult
    private func settleInkWrite(_ receipt: AsyncInkCommitPlan.Receipt) -> AsyncSaveResult {
        guard let active = activeInkWrite else { return .fallback }
        activeInkWrite = nil
        let docID = active.docID, pageID = active.page.slide.id
        guard root == active.root, let i = index(docID), bases[docID] != nil else {
            reportError("Emplacement du carnet modifié pendant l'enregistrement. Le reçu n'est pas appliqué à une autre bibliothèque.")
            return .retry
        }
        switch receipt.outcome {
        case .notStarted: return .fallback
        case .interrupted:
            pendingInk[docID, default: [:]][pageID] = active.drawing
            failedDocuments.insert(docID)
            reportError("Enregistrement interrompu : le dessin reste disponible pour la reprise.")
            return .retry
        case .pageOnly, .committed:
            // Ne pas remplacer le Slide ni le carnet : une commande utilisateur
            // peut avoir déjà modifié leurs valeurs sur MainActor.
            bases[docID]?.pages[pageID] = active.page
            bases[docID]?.baseInk[pageID] = active.drawing
            bases[docID]?.seen[pageID.uuidString + ".json"] = receipt.pageDate
            inkHashes[pageID] = active.page.inkHash
            if receipt.outcome == .pageOnly {
                failedDocuments.insert(docID)
                reportError("L'encre est enregistrée ; les métadonnées doivent être réconciliées.")
                return .retry
            }
            bases[docID]?.meta = active.meta
            bases[docID]?.seen["document.json"] = receipt.metaDate
            documents[i].updatedAt = max(documents[i].updatedAt, active.meta.updatedAt)
            BackupManager.shared.schedule(docID)
            return .committed
        }
    }
}
