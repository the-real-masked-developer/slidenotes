import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Chargement

    /// (Re)lit la bibliothèque depuis le disque (au lancement, au retour dans l'app : récupère les changements
    /// faits sur l'autre appareil via iCloud Drive).
    func load() {
        retryPendingWrites()
        guard !hasPendingWrites else { return }
        let fm = FileManager.default
        let dirs: [URL]
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            StorageManager.requestDownloads(in: root)
            dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        } catch { reportError("Bibliothèque inaccessible : " + error.localizedDescription); return }
        let decoder = JSONDecoder()
        var docs: [ScanDocument] = []
        let previousBases = bases
        bases = [:]
        for dir in dirs where UUID(uuidString: dir.lastPathComponent) != nil {
            StorageManager.requestDownloads(in: dir)
            if let r = readNotebook(dir) {
                docs.append(r.0)
                bases[r.0.id] = r.1
            } else if let id = UUID(uuidString: dir.lastPathComponent), let old = document(id) {
                docs.append(old)
                bases[id] = previousBases[id]
                reportError("Un carnet n'a pas pu être relu. Sa dernière version connue est conservée.")
            } else {
                reportError("Un carnet est indisponible ou en cours de téléchargement. Réessaie après la synchronisation.")
            }
        }
        documents = docs
        if fm.fileExists(atPath: foldersURL.path) {
            do { folderRecords = try decoder.decode([LibraryFolder].self, from: Data(contentsOf: foldersURL)) }
            catch { reportError("Les dossiers ne sont pas lisibles : " + error.localizedDescription) }
        } else if !fm.fileExists(atPath: root.appendingPathComponent(".folders.json.icloud").path) {
            folderRecords = []
        }
        purgeTrash()
    }

    /// Demande le téléchargement iCloud des fichiers d'un carnet avant de l'ouvrir.
    func prepare(_ docID: UUID) { StorageManager.requestDownloads(in: folder(docID)) }

    // MARK: Lecture / écriture synchronisées

    private func readNotebook(_ dir: URL) -> (ScanDocument, DocBase)? {
        // Rejouer uniquement les transactions de cet appareil et d'un format modifiable.
        // Un conflit ne fait pas disparaître le carnet : lecture seule jusqu'à reprise.
        if (PageWriteJournal.hasDirectory(dir) || AsyncInkCommitPlan.hasPending(dir)),
           let stored = SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir)),
           NotebookFormat.canWrite(stored: stored.format) {
            do {
                let batchRecovered = try AsyncInkCommitPlan.recover(dir)
                let recovered = try PageWriteJournal.recoverNotebook(dir)
                journalBlocked.remove(stored.id)
                if recovered || batchRecovered { BackupManager.shared.schedule(stored.id) }
            } catch {
                journalBlocked.insert(stored.id)
                reportError("Un enregistrement interrompu nécessite une reprise. Le carnet reste en lecture seule ; le journal et les fichiers sont conservés.")
            }
        }
        let identifier = UUID(uuidString: dir.lastPathComponent)
        if identifier.map({ !journalBlocked.contains($0) }) ?? true { SyncIO.resolveConflicts(in: dir) }
        StorageManager.requestDownloads(in: SyncIO.pagesDir(dir))
        guard var meta = SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir)) else { return nil }
        if NotebookFormat.canWrite(stored: meta.format) { newerFormat.remove(meta.id) } else { newerFormat.insert(meta.id) }
        var pages: [UUID: StoredPage] = [:]
        if let legacy = meta.slides {
            guard !journalBlocked.contains(meta.id) else { return nil }
            // Ancien format (tout dans document.json) → une page = un fichier.
            for s in legacy {
                let ink = (try? Data(contentsOf: dir.appendingPathComponent("\(s.id.uuidString)-drawing.pk"))).map(SyncIO.hash) ?? ""
                let p = StoredPage(slide: s, inkHash: ink, rev: SyncIO.newRev(), device: SyncIO.deviceID, modified: .now)
                guard SyncIO.write(p, to: SyncIO.pageURL(dir, s.id)) else {
                    reportError("Migration du carnet interrompue : l'ancien format est conservé.")
                    return nil
                }
                pages[s.id] = p
            }
            meta.slides = nil
            meta.pageOrder = legacy.map(\.id)
            meta.rev = SyncIO.newRev()
            guard SyncIO.write(meta, to: SyncIO.metaURL(dir)) else {
                reportError("Migration du carnet non terminée : réessaie après avoir libéré de l'espace.")
                return nil
            }
        } else {
            let files = (try? FileManager.default.contentsOfDirectory(at: SyncIO.pagesDir(dir), includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == "json" {
                if let p = SyncIO.read(StoredPage.self, at: url) { pages[p.slide.id] = p }
            }
        }
        // Normaliser en mémoire uniquement : les anciens fichiers ne sont pas réécrits à l'ouverture.
        for id in Array(pages.keys) {
            if var record = pages[id] {
                record.slide = record.slide.aligningLecturePhotos()
                pages[id] = record
            }
        }
        // Ordre : celui du carnet, puis les pages « orphelines » (ajoutées ailleurs) : aucune page n'est jamais perdue.
        var order = meta.pageOrder.filter { pages[$0] != nil }
        let orphans = pages.values.filter { !meta.pageOrder.contains($0.slide.id) }.sorted { $0.modified < $1.modified }
        order += orphans.map(\.slide.id)
        let doc = ScanDocument(id: meta.id, title: meta.title, createdAt: meta.createdAt, updatedAt: meta.updatedAt,
                               slides: order.compactMap { pages[$0]?.slide }, coverHex: meta.coverHex,
                               folderID: meta.folderID, defaultPaper: meta.defaultPaper, defaultTone: meta.defaultTone,
                               deletedAt: meta.deletedAt, decks: meta.decks, horizontal: meta.horizontal,
                               landscape: meta.landscape, favorite: meta.favorite, coverFont: meta.coverFont,
                               coverStyle: meta.coverStyle, aiNotes: meta.aiNotes,
                               lectureLayout: meta.lectureLayout, aiInPanel: meta.aiInPanel,
                               showSlideText: meta.showSlideText, schemaText: meta.schemaText,
                               coverLabel: meta.coverLabel, captureRequest: meta.captureRequest,
                               lectureTemplate: meta.lectureTemplate, pressureCurve: meta.pressureCurve,
                               lectureNoteAppearance: meta.lectureNoteAppearance, typingFont: meta.typingFont, typingSize: meta.typingSize)
        for (id, p) in pages { inkHashes[id] = p.inkHash }
        return (doc, DocBase(meta: meta, pages: pages, seen: seenDates(dir)))
    }

    private func seenDates(_ dir: URL) -> [String: Date] {
        var r: [String: Date] = [:]
        if let d = SyncIO.modificationDate(SyncIO.metaURL(dir)) { r["document.json"] = d }
        for url in (try? FileManager.default.contentsOfDirectory(at: SyncIO.pagesDir(dir), includingPropertiesForKeys: nil)) ?? [] {
            if let d = SyncIO.modificationDate(url) { r[url.lastPathComponent] = d }
        }
        return r
    }

    /// Écrit le carnet : seules les pages modifiées sont réécrites. Si l'autre appareil a modifié la même chose
    /// entre-temps, les deux versions sont fusionnées (rien n'est écrasé).
    func persist(_ i: Int, changedPages: Set<UUID>? = nil) {
        finishAsyncInkWrite()
        guard recoverPendingBatch(documents[i].id) else { return }
        guard !newerFormat.contains(documents[i].id) else { return }   // version plus récente : lecture seule
        let id = documents[i].id
        guard !journalBlocked.contains(id) else {
            reportError("Reprise du journal nécessaire avant toute modification du carnet.")
            return
        }
        // Un lot antérieurement non confirmé, une suppression ou une base absente
        // peuvent contenir d'autres modifications : ne jamais les exclure.
        let scoped = !hasPendingWrites(for: id) && bases[id]?.deleted.isEmpty == true
            ? changedPages.flatMap { scopedPagePositions($0, in: i) } : nil
        setUpdatedAt(.now, at: i)
        let doc = documents[i]
        failedDocuments.insert(doc.id)
        guard pendingInk[doc.id]?.isEmpty != false else { return }
        let dir = folder(doc.id)
        let fm = FileManager.default
        do { try fm.createDirectory(at: SyncIO.pagesDir(dir), withIntermediateDirectories: true) }
        catch { reportError("Enregistrement impossible : " + error.localizedDescription); return }
        var base = bases[doc.id] ?? DocBase(meta: StoredNotebook(doc, rev: ""), pages: [:])

        // Avant la première page utilisant des médias révisés, promouvoir le
        // format. Les clients anciens restent en lecture seule et voient le
        // cliché de secours sous le nom historique. Aucune rétrogradation.
        if (base.meta.format ?? 1) < 7, !base.meta.rev.isEmpty,
           doc.slides.contains(where: { $0.photos.contains { $0.captureMediaID != nil || $0.captureMediaHistory?.isEmpty == false } }) {
            let metaURL = SyncIO.metaURL(dir)
            guard var disk = SyncIO.read(StoredNotebook.self, at: metaURL),
                  disk.rev == base.meta.rev, NotebookFormat.canWrite(stored: disk.format) else {
                reportError("Révision photo en attente : synchronise le carnet avant de réessayer."); return
            }
            disk.format = 7; disk.rev = SyncIO.newRev(); disk.device = SyncIO.deviceID
            let receipt = SyncIO.writeStamped(disk, to: metaURL)
            guard receipt.written else { reportError("Protection du format non enregistrée."); return }
            base.meta = disk; base.seen["document.json"] = receipt.date; bases[doc.id] = base
        }

        // 1) Pages modifiées
        for j in scoped ?? Array(doc.slides.indices) {
            let slide = doc.slides[j]
            let b = base.pages[slide.id]
            let hash = inkHashes[slide.id] ?? b?.inkHash ?? ""
            if let b, b.slide == slide, b.inkHash == hash { continue }
            var record = StoredPage(slide: slide, inkHash: hash, rev: SyncIO.newRev(), device: SyncIO.deviceID, modified: .now)
            if let b, hash == b.inkHash { record.inkSnapshotHash = b.inkSnapshotHash }
            let url = SyncIO.pageURL(dir, slide.id)
            if let b, let disk = SyncIO.read(StoredPage.self, at: url), disk.rev != b.rev {
                record.slide = Merge.slide(base: b.slide, ours: slide, theirs: disk.slide)
                if hash == b.inkHash {
                    record.inkHash = disk.inkHash
                    record.inkSnapshotHash = disk.inkSnapshotHash
                }
            }
            let receipt = SyncIO.writeStamped(record, to: url)
            guard receipt.written else {
                bases[doc.id] = base
                reportError("Enregistrement d'une page impossible. Les modifications restent en mémoire ; réessaie avant de fermer l'app.")
                return
            }
            setStoredSlide(record.slide, at: j, in: i)
            base.pages[slide.id] = record
            base.seen[url.lastPathComponent] = receipt.date
            inkHashes[slide.id] = record.inkHash
        }

        // 2) Pages supprimées ici (sauf si l'autre appareil les a modifiées entre-temps : on les garde)
        let deleted = base.deleted
        for id in deleted {
            let url = SyncIO.pageURL(dir, id)
            if let b = base.pages[id], let disk = SyncIO.read(StoredPage.self, at: url), disk.rev != b.rev {
                documents[i].slides.append(disk.slide)
                base.pages[id] = disk
                base.seen[url.lastPathComponent] = nil
            } else {
                // Les médias restent disponibles pour Annuler, les autres pages et les conflits.
                // Leur collecte sera une opération distincte, après vérification des références.
                do {
                    if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                } catch {
                    bases[doc.id] = base
                    reportError("Suppression de page non enregistrée : " + error.localizedDescription)
                    return
                }
                base.pages[id] = nil
                base.seen[url.lastPathComponent] = nil
            }
        }
        // 3) Métadonnées et ordre des pages
        var candidate = documents[i]
        var mergedMetadata = false
        var meta = StoredNotebook(candidate, rev: SyncIO.newRev())
        // Ne pas rétrograder le format si une page synchronisée n'est pas encore téléchargée.
        meta.format = max(meta.format ?? 1, base.meta.format ?? 1)
        meta.pageOrder = Self.order(ours: candidate.slides.map(\.id), base: base.meta.pageOrder, deleted: deleted)
        if !base.meta.rev.isEmpty, let disk = SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir)), disk.rev != base.meta.rev {
            mergedMetadata = true
            var merged = Merge.meta(base: base.meta, ours: meta, theirs: disk, deleted: deleted)
            merged.rev = meta.rev
            merged.device = meta.device
            merged.slides = nil
            meta = merged
            meta.apply(to: &candidate)
            let byID = Dictionary(candidate.slides.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            candidate.slides = meta.pageOrder.compactMap { byID[$0] }
                + candidate.slides.filter { !meta.pageOrder.contains($0.id) }
        }
        let metaReceipt = SyncIO.writeStamped(meta, to: SyncIO.metaURL(dir))
        guard metaReceipt.written else {
            bases[doc.id] = base
            reportError("Enregistrement du carnet impossible. Réessaie avant de fermer l'app.")
            return
        }
        // Appliquer les métadonnées fusionnées uniquement après confirmation disque.
        if mergedMetadata { documents[i] = candidate }
        base.deleted = []
        base.meta = meta
        // Acquitter seulement les fichiers réellement écrits sous coordination.
        // Les dates des pages distantes non consultées restent inchangées.
        base.seen["document.json"] = metaReceipt.date
        bases[doc.id] = base
        failedDocuments.remove(doc.id)
        if !hasPendingWrites { persistenceError = nil }
        BackupManager.shared.schedule(doc.id)   // sauvegarde .sidenotes automatique (différée)
    }

    /// Mon ordre de pages, en gardant à leur place les pages connues mais pas encore téléchargées.
    private static func order(ours: [UUID], base: [UUID], deleted: Set<UUID>) -> [UUID] {
        PageOrderReconciliation.preservingMissing(ours: ours, base: base, deleted: deleted)
    }

    // MARK: Synchronisation pendant l'édition

    /// Un autre appareil a-t-il modifié ce carnet depuis la dernière lecture ?
    func hasRemoteChanges(_ docID: UUID) -> Bool {
        guard activeInkWrite == nil else { return false }
        guard let base = bases[docID] else { return false }
        let dir = folder(docID)
        // Une reprise locale peut déjà contenir une paire partiellement écrite.
        // Ne pas faire évoluer cette paire sous un journal en attente.
        if !hasPendingWrites(for: docID) { SyncIO.resolveConflicts(in: dir) }
        StorageManager.requestDownloads(in: SyncIO.pagesDir(dir))
        let now = seenDates(dir)
        for (name, date) in now where base.seen[name] != date {
            if name == "document.json" {
                if let m = SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir)), m.rev != base.meta.rev { return true }
            } else if let id = UUID(uuidString: String(name.dropLast(5))) {
                if let p = SyncIO.read(StoredPage.self, at: SyncIO.pageURL(dir, id)), p.rev != base.pages[id]?.rev { return true }
            }
        }
        bases[docID]?.seen = now
        return false
    }

    /// Relit le carnet depuis le disque (après avoir enregistré et fusionné nos modifications).
    func refresh(_ docID: UUID) {
        finishAsyncInkWrite()
        guard !failedDocuments.contains(docID), pendingInk[docID]?.isEmpty != false else { return }
        guard let i = index(docID), let r = readNotebook(folder(docID)) else { return }
        documents[i] = r.0
        bases[docID] = r.1
    }

    /// Lit l'encre d'une page et la retient comme base de fusion.
    func loadInk(_ docID: UUID, _ slideID: UUID) -> PKDrawing {
        finishAsyncInkWrite()
        if let drawing = pendingInk[docID]?[slideID] { return drawing }
        let expected = bases[docID]?.pages[slideID]?.inkHash ?? inkHashes[slideID] ?? ""
        let result = SyncIO.readInk(at: drawingURL(docID, slideID), expectedHash: expected,
                                    snapshotHash: bases[docID]?.pages[slideID]?.inkSnapshotHash)
        if let issue = result.issue {
            inkReadIssues[docID, default: [:]][slideID] = issue
            // Ne jamais mémoriser le substitut d'affichage comme une base de fusion.
            return bases[docID]?.baseInk[slideID] ?? PKDrawing()
        }
        inkReadIssues[docID]?[slideID] = nil
        if inkReadIssues[docID]?.isEmpty == true { inkReadIssues[docID] = nil }
        let d: PKDrawing
        switch result {
        case .loaded(let drawing): d = drawing
        case .blank: d = PKDrawing()
        case .unavailable, .corrupt: return PKDrawing() // déjà traités ci-dessus
        }
        bases[docID]?.baseInk[slideID] = d
        return d
    }

    func othersEditing(_ docID: UUID) -> [String] { SyncIO.othersPresent(in: folder(docID)) }
    func announcePresence(_ docID: UUID) { SyncIO.announce(in: folder(docID)) }
    func leavePresence(_ docID: UUID) { SyncIO.leave(folder(docID)) }

    func saveFolders() {
        foldersDirty = !SyncIO.write(folderRecords, to: foldersURL)
        if foldersDirty { reportError("Impossible d'enregistrer les dossiers. Réessaie avant de fermer l'app.") }
    }

    func retryPendingWrites() {
        finishAsyncInkWrite()
        if foldersDirty { saveFolders() }
        for id in Array(failedDocuments.union(pendingInk.keys)) {
            guard let doc = document(id), let i = index(id) else { continue }
            if let pending = pendingInk[id], !pending.isEmpty {
                let notes = Dictionary(doc.slides.compactMap { slide -> (UUID, PageNotes)? in
                    guard let drawing = pending[slide.id] else { return nil }
                    return (slide.id, PageNotes(drawing: drawing, boxes: slide.textBoxes, images: slide.images, photos: slide.photos))
                }, uniquingKeysWith: { first, _ in first })
                _ = saveNotes(id, notes)
            } else { persist(i) }
        }
        if !hasPendingWrites { persistenceError = nil }
    }

}
