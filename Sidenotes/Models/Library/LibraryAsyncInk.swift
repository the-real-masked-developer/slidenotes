import Foundation
import PencilKit

extension LibraryStore {
    struct PendingPageValue {
        let before: Slide
        let page: StoredPage
        let drawing: PKDrawing?
    }
    struct ActiveInkWrite {
        let token: UUID
        let docID: UUID
        let root: URL
        let pages: [PendingPageValue]
        let meta: StoredNotebook
        let job: StorageWriteJob<AsyncInkCommitPlan.Receipt>
    }
    enum AsyncSaveResult { case committed, fallback, retry }

    /// Une commande couvre le lot de notes, de texte et de tableaux. Un
    /// changement de structure ou un conflit distant retourne au chemin de fusion.
    func saveInkOffMain(_ docID: UUID, notes: [UUID: PageNotes],
                        rich: [UUID: Data] = [:], margins: [UUID: CGFloat?] = [:],
                        tables: [UUID: [PageTable]] = [:]) async -> AsyncSaveResult {
        let ids = Set(notes.keys).union(rich.keys).union(margins.keys).union(tables.keys)
        guard !ids.isEmpty, activeInkWrite == nil, !hasPendingWrites(for: docID),
              !hasInkReadIssue(for: docID), !newerFormat.contains(docID),
              let i = index(docID), let positions = scopedPagePositions(ids, in: i),
              let base = bases[docID], base.deleted.isEmpty, !base.meta.rev.isEmpty,
              base.meta.slides == nil, documents[i].deletedAt == nil else { return .fallback }
        // Le chemin différentiel ne peut pas promouvoir le format d'un carnet.
        guard (base.meta.format ?? 1) >= 7 || !notes.values.contains(where: { $0.photos.contains { $0.captureMediaID != nil || $0.captureMediaHistory?.isEmpty == false } }) else { return .fallback }
        var actualMeta = StoredNotebook(documents[i], rev: base.meta.rev)
        actualMeta.updatedAt = base.meta.updatedAt
        actualMeta.device = base.meta.device
        actualMeta.format = base.meta.format
        guard actualMeta == base.meta else { return .fallback }
        let now = Date.now
        var values: [PendingPageValue] = [], requests: [AsyncInkCommitPlan.Page] = []
        let encoder = JSONEncoder()
        for j in positions {
            let slide = documents[i].slides[j], id = slide.id
            guard let old = base.pages[id], slide == old.slide else { return .fallback }
            var next = slide
            if let note = notes[id] {
                next.textBoxes = note.boxes; next.photos = note.photos; next.images = note.images
            }
            if let value = rich[id] { next.richText = value }
            if let value = margins[id] { next.keyboardMargin = value }
            if let value = tables[id] { next.tables = value.isEmpty ? nil : value }
            var page = StoredPage(slide: next, inkHash: old.inkHash, rev: SyncIO.newRev(),
                                  device: SyncIO.deviceID, modified: now)
            page.inkSnapshotHash = old.inkSnapshotHash
            var ink: Data?, drawing: PKDrawing?
            if let note = notes[id], note.inkDirty {
                let bytes = note.drawing.dataRepresentation()
                let digest = InkRevisionStore.digest(bytes)
                let hash = note.drawing.strokes.isEmpty ? "" : String(digest.prefix(24))
                if hash != old.inkHash || (old.inkSnapshotHash != nil && old.inkSnapshotHash != digest) {
                    ink = bytes; drawing = note.drawing
                    page.inkHash = hash; page.inkSnapshotHash = digest
                }
            }
            guard next != slide || ink != nil else { continue }
            guard let json = try? encoder.encode(page), let baseJSON = try? encoder.encode(old) else { return .fallback }
            requests.append(.init(id: id, baseRevision: old.rev, baseInkHash: old.inkHash,
                                  baseSnapshotHash: old.inkSnapshotHash, ink: ink, json: json, baseJSON: baseJSON))
            values.append(.init(before: slide, page: page, drawing: drawing))
        }
        guard !requests.isEmpty else { return .committed }
        var meta = base.meta
        meta.rev = SyncIO.newRev(); meta.device = SyncIO.deviceID; meta.updatedAt = now
        guard let metaJSON = try? encoder.encode(meta), let baseMetaJSON = try? encoder.encode(base.meta) else { return .fallback }
        let plan = AsyncInkCommitPlan(notebook: folder(docID), baseMetaRevision: base.meta.rev,
                                      metaJSON: metaJSON, pages: requests, baseMetaJSON: baseMetaJSON)
        let token = UUID()
        let previousHashes = Set(requests.compactMap(\.baseSnapshotHash))
        let job = StorageIOWorker.submit {
            let receipt = plan.run()
            if receipt.outcome == .committed {
                InkRevisionMaintenance.runIfDue(notebook: plan.notebook, protect: previousHashes)
            }
            return receipt
        }
        activeInkWrite = ActiveInkWrite(token: token, docID: docID, root: root,
                                        pages: values, meta: meta, job: job)
        let receipt = await job.value()
        guard activeInkWrite?.token == token else { return .fallback }
        return settleInkWrite(receipt)
    }

    func finishAsyncInkWrite() {
        guard let active = activeInkWrite else { return }
        _ = settleInkWrite(active.job.wait())
    }

    @discardableResult
    private func settleInkWrite(_ receipt: AsyncInkCommitPlan.Receipt) -> AsyncSaveResult {
        guard let active = activeInkWrite else { return .fallback }
        activeInkWrite = nil
        let docID = active.docID
        guard root == active.root, let i = index(docID), bases[docID] != nil else {
            reportError("Emplacement du carnet modifié pendant l'enregistrement.")
            return .retry
        }
        if receipt.outcome == .notStarted { return .fallback }
        for item in active.pages {
            let id = item.page.slide.id
            guard receipt.completed.contains(id) else { continue }
            bases[docID]?.pages[id] = item.page
            bases[docID]?.seen[id.uuidString + ".json"] = receipt.pageDates[id]
            inkHashes[id] = item.page.inkHash
            if let drawing = item.drawing { bases[docID]?.baseInk[id] = drawing }
            if let j = scopedPagePositions([id], in: i)?.first {
                let current = documents[i].slides[j]
                // Une commande synchrone a pu modifier la page avant la
                // barrière : préserver sa mutation plus récente.
                let next = current == item.before ? item.page.slide :
                    Merge.slide(base: item.before, ours: current, theirs: item.page.slide)
                setStoredSlide(next, at: j, in: i)
            }
        }
        guard receipt.outcome == .committed else {
            failedDocuments.insert(docID)
            reportError("Enregistrement interrompu : le lot complet est conservé dans le journal.")
            return .retry
        }
        bases[docID]?.meta = active.meta
        bases[docID]?.seen["document.json"] = receipt.metaDate
        setUpdatedAt(max(documents[i].updatedAt, active.meta.updatedAt), at: i)
        BackupManager.shared.schedule(docID)
        return .committed
    }

    /// Reprise avant une commande synchrone. Ne jamais écraser un lot
    /// non récupéré ; le journal garde l'intégralité des pages préparées.
    func recoverPendingBatch(_ docID: UUID) -> Bool {
        let dir = folder(docID)
        guard AsyncInkCommitPlan.hasPending(dir) else { return true }
        do {
            if let plan = try AsyncInkCommitPlan.pendingPlan(dir), try AsyncInkCommitPlan.recover(dir) {
                let decoder = JSONDecoder()
                for request in plan.pages {
                    let page = try decoder.decode(StoredPage.self, from: request.json)
                    let id = request.id
                    if let i = index(docID), let j = scopedPagePositions([id], in: i)?.first,
                       let previous = bases[docID]?.pages[id]?.slide {
                        let current = documents[i].slides[j]
                        let next = current == previous ? page.slide :
                            Merge.slide(base: previous, ours: current, theirs: page.slide)
                        setStoredSlide(next, at: j, in: i)
                    }
                    bases[docID]?.pages[id] = page
                    if let bytes = request.ink { bases[docID]?.baseInk[id] = try PKDrawing(data: bytes) }
                    inkHashes[id] = page.inkHash
                }
                let meta = try decoder.decode(StoredNotebook.self, from: plan.metaJSON)
                bases[docID]?.meta = meta
                bases[docID]?.seen = [:]
                journalBlocked.remove(docID)
                BackupManager.shared.schedule(docID)
            }
            return true
        } catch {
            failedDocuments.insert(docID)
            reportError("Un lot interrompu doit être récupéré avant tout nouvel enregistrement.")
            return false
        }
    }
}
