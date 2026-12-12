import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Pages

    /// Préparer sans effet de bord : valider toutes les références existantes
    /// et encoder toutes les nouvelles données avant la moindre écriture.
    private func reviewFiles(docID: UUID, slideID: UUID, model: ReviewModel,
                             existing: Slide?) throws -> [(url: URL, data: Data?)] {
        let fm = FileManager.default
        var entries: [(url: URL, data: Data?)] = []
        let original = originalURL(docID, slideID)
        if let existing, existing.hasPhoto {
            _ = try SyncIO.readRequiredMedia(at: original)
            guard model.hasPhoto else { throw CocoaError(.fileReadCorruptFile) }
        } else if existing == nil, model.hasPhoto {
            entries.append((original, model.originalData))
        }
        for block in model.blocks where block.kind == .image {
            let url = blockImageURL(docID, block.id)
            if fm.fileExists(atPath: url.path) || SyncIO.hasDownloadPlaceholder(at: url)
                || existing?.blocks.contains(where: { $0.id == block.id && $0.kind == .image }) == true {
                _ = try SyncIO.readRequiredMedia(at: url)
            } else {
                entries.append((url, model.blockImages[block.id]?.jpegData(compressionQuality: 0.85)))
            }
        }
        if existing == nil, !model.drawing.strokes.isEmpty {
            entries.append((drawingURL(docID, slideID), model.drawing.dataRepresentation()))
        }
        // Dernière écriture : le rognage est le seul fichier existant que cette
        // opération peut remplacer. Le dessin d'une page existante est intouchable.
        if model.hasPhoto || existing?.hasPhoto == true {
            entries.append((croppedURL(docID, slideID), model.cropped?.jpegData(compressionQuality: 0.88)))
        }
        return entries
    }

    func insertionIndex(_ i: Int, after: UUID?) -> Int {
        guard let after, let j = documents[i].slides.firstIndex(where: { $0.id == after }) else {
            return documents[i].slides.count
        }
        return j + 1
    }

    @discardableResult
    func addSlide(to docID: UUID, model: ReviewModel, after: UUID? = nil) -> UUID? {
        guard let i = index(docID), !newerFormat.contains(docID), !hasInkReadIssue(for: docID) else {
            reportError("Carnet indisponible en écriture. Réessaie après la synchronisation.")
            return nil
        }
        // Une page en attente de confirmation garde son UUID : aucun nouvel
        // enregistrement lors d'un deuxième toucher sur Valider.
        if let sid = model.slideID {
            guard documents[i].slides.contains(where: { $0.id == sid }) else {
                reportError("La page en attente est indisponible. Réessaie après la synchronisation.")
                return nil
            }
            return updateSlide(in: docID, model: model) ? sid : nil
        }
        let slide = Slide(id: UUID(), hasPhoto: model.hasPhoto, quad: model.quad, detectedQuad: model.detectedQuad,
                          enhance: model.enhance, text: model.text, ocrText: model.ocrText, createdAt: .now,
                          version: 0, textBoxes: model.textBoxes, blocks: model.blocks)
        do {
            let entries = try reviewFiles(docID: docID, slideID: slide.id, model: model, existing: nil)
            return try SyncIO.commitMedia(entries) { () -> UUID? in
                if let ink = entries.first(where: { $0.url == drawingURL(docID, slide.id) })?.data {
                    inkHashes[slide.id] = SyncIO.hash(ink)
                }
                documents[i].slides.insert(slide, at: insertionIndex(i, after: after))
                model.slideID = slide.id
                persist(i)
                return hasPendingWrites(for: docID) ? nil : slide.id
            }
        } catch {
            reportError("Impossible d'enregistrer la page : " + error.localizedDescription)
            return nil
        }
    }

    /// Nouvelle page qui ressemble à la page `like` (papier, teinte, orientation, marge clavier, cadres du mode cours),
    /// voir `NewPageRule`. Insérée après `after`, ou avant `before`.
    @discardableResult
    func addPage(to docID: UUID, like ref: UUID?, after: UUID? = nil, before: UUID? = nil) -> UUID? {
        guard let i = index(docID) else { return nil }
        let doc = documents[i]
        func look(_ s: Slide) -> NewPageRule.Look<LectureTemplate> {
            NewPageRule.Look(paper: s.paper, tone: s.tone, landscape: s.isLandscape, keyboardMargin: s.keyboardMargin,
                             lecture: s.lecture, isCover: s.isCover, isPDF: s.isPDF)
        }
        let notebook = NewPageRule.Look<LectureTemplate>(paper: doc.defaultPaper ?? PaperStyle.defaultStyle.rawValue, tone: nil,
                                                         landscape: doc.landscape ?? false)
        let next = NewPageRule.next(after: ref.flatMap { r in doc.slides.first { $0.id == r } }.map(look),
                                    notebook: notebook, lectureActive: doc.lectureTemplate != nil)
        var slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false, text: "",
                          ocrText: "", createdAt: .now, version: 0, paper: next.paper, tone: next.tone)
        slide.landscape = next.landscape ? true : nil
        slide.keyboardMargin = next.keyboardMargin
        slide.lecture = next.lecture
        if let before, let j = documents[i].slides.firstIndex(where: { $0.id == before }) {
            documents[i].slides.insert(slide, at: j)
        } else {
            documents[i].slides.insert(slide, at: insertionIndex(i, after: after))
        }
        persist(i)
        return slide.id
    }

    @discardableResult
    func addBlankPage(to docID: UUID, after: UUID?, paper: PaperStyle, tone: PaperTone? = nil) -> UUID? {
        guard let i = index(docID) else { return nil }
        var slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false, text: "",
                          ocrText: "", createdAt: .now, version: 0, paper: paper.rawValue, tone: tone?.rawValue)
        if documents[i].landscape == true { slide.landscape = true }     // orientation mémorisée par carnet
        documents[i].slides.insert(slide, at: insertionIndex(i, after: after))
        persist(i)
        return slide.id
    }

    /// Un seul lot de nouvelles pages clavier déjà paginées ; aucune page source n'est réécrite.
    func appendCompiledAINotes(to docID: UUID, pages: [Data]) -> [UUID] {
        guard !pages.isEmpty, let i = index(docID), !newerFormat.contains(docID),
              !hasInkReadIssue(for: docID), !hasPendingWrites(for: docID) else { return [] }
        let landscape = documents[i].landscape == true
        let added = pages.map { data -> Slide in
            var page = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full,
                             enhance: false, text: "", ocrText: "", createdAt: .now, version: 0,
                             paper: PaperStyle.keyboard.rawValue)
            page.landscape = landscape ? true : nil
            page.richText = data
            return page
        }
        documents[i].slides.append(contentsOf: added)
        persist(i, changedPages: Set(added.map(\.id)))
        // Si l'écriture échoue, le dépôt conserve le lot en mémoire pour réessai.
        return added.map(\.id)
    }

    @discardableResult
    func duplicatePage(_ slideID: UUID, in docID: UUID) -> UUID? {
        finishAsyncInkWrite()
        guard let i = index(docID), let original = documents[i].slides.first(where: { $0.id == slideID }) else { return nil }
        var copy = original
        copy.id = UUID()
        copy.createdAt = .now
        copy.exportedAt = nil
        copy.isCover = false
        let fm = FileManager.default
        var created: [URL] = []
        func copyFile(_ source: URL, _ destination: URL, required: Bool = true) throws {
            if !required && !fm.fileExists(atPath: source.path) { return }
            try fm.copyItem(at: source, to: destination)
            created.append(destination)
            guard fm.contentsEqual(atPath: source.path, andPath: destination.path) else { throw CocoaError(.fileReadCorruptFile) }
        }
        do {
            try copyFile(originalURL(docID, original.id), originalURL(docID, copy.id), required: original.hasPhoto)
            try copyFile(croppedURL(docID, original.id), croppedURL(docID, copy.id), required: original.hasPhoto)
            try copyCommittedInk(from: docID, page: original.id, to: docID, target: copy.id, created: &created)
            if original.isPDF { try copyFile(paths.pdfPage(docID, original.id), paths.pdfPage(docID, copy.id)) }
            copy.blocks = try original.blocks.map { block in
                var b = block; b.id = UUID()
                if b.kind == .image { try copyFile(blockImageURL(docID, block.id), blockImageURL(docID, b.id)) }
                return b
            }
            copy.images = try original.images.map { img in
                var n = img; n.id = UUID()
                try copyFile(pageImageURL(docID, img.id), pageImageURL(docID, n.id))
                return n
            }
            copy.textBoxes = original.textBoxes.map { var t = $0; t.id = UUID(); return t }
            copy.photos = try original.photos.map { ph in
                try ph.duplicatingMedia { old, new in
                    try copyFile(paths.photoCropped(docID, old), paths.photoCropped(docID, new))
                    try copyFile(paths.photoOriginal(docID, old), paths.photoOriginal(docID, new))
                }
            }
            if fm.fileExists(atPath: drawingURL(docID, copy.id).path) {
                inkHashes[copy.id] = SyncIO.hash(try Data(contentsOf: drawingURL(docID, copy.id)))
            }
        } catch {
            for url in created { try? fm.removeItem(at: url) }
            reportError("Duplication impossible : " + error.localizedDescription)
            return nil
        }
        documents[i].slides.insert(copy, at: insertionIndex(i, after: slideID))
        persist(i)
        return copy.id
    }

    /// Copie une page (et tous ses fichiers) vers un autre carnet, ou le même, après la page indiquée
    /// (`after` nil : à la fin ; `before` : juste avant cette page). Rien n'est perdu en cas d'erreur.
    @discardableResult
    func copyPage(_ slideID: UUID, from src: UUID, to dst: UUID, after: UUID? = nil, before: UUID? = nil) -> UUID? {
        finishAsyncInkWrite()
        guard let si = index(src), let di = index(dst),
              let original = documents[si].slides.first(where: { $0.id == slideID }) else { return nil }
        var copy = original
        copy.id = UUID()
        copy.createdAt = .now
        copy.exportedAt = nil
        copy.isCover = false
        let fm = FileManager.default
        try? fm.createDirectory(at: folder(dst), withIntermediateDirectories: true)
        var created: [URL] = []
        func copyFile(_ source: URL, _ destination: URL, required: Bool = true) throws {
            if !required && !fm.fileExists(atPath: source.path) { return }
            try fm.copyItem(at: source, to: destination)
            created.append(destination)
        }
        do {
            try copyFile(originalURL(src, original.id), originalURL(dst, copy.id), required: false)
            try copyFile(croppedURL(src, original.id), croppedURL(dst, copy.id), required: false)
            try copyCommittedInk(from: src, page: original.id, to: dst, target: copy.id, created: &created)
            if original.isPDF { try copyFile(paths.pdfPage(src, original.id), paths.pdfPage(dst, copy.id)) }
            copy.blocks = try original.blocks.map { block in
                var b = block; b.id = UUID()
                if b.kind == .image { try copyFile(blockImageURL(src, block.id), blockImageURL(dst, b.id), required: false) }
                return b
            }
            copy.images = try original.images.map { img in
                var n = img; n.id = UUID()
                try copyFile(pageImageURL(src, img.id), pageImageURL(dst, n.id), required: false)
                return n
            }
            copy.textBoxes = original.textBoxes.map { var t = $0; t.id = UUID(); return t }
            copy.photos = try original.photos.map { ph in
                try ph.duplicatingMedia { old, new in
                    let required = ph.retainedMediaIDs.count > 1 || ph.captureComposite == true
                    try copyFile(paths.photoCropped(src, old), paths.photoCropped(dst, new), required: required)
                    try copyFile(paths.photoOriginal(src, old), paths.photoOriginal(dst, new), required: required)
                }
            }
            if fm.fileExists(atPath: drawingURL(dst, copy.id).path) {
                inkHashes[copy.id] = SyncIO.hash(try Data(contentsOf: drawingURL(dst, copy.id)))
            }
        } catch {
            for url in created { try? fm.removeItem(at: url) }
            reportError("Copie de page impossible : " + error.localizedDescription)
            return nil
        }
        var at = insertionIndex(di, after: after)
        if let before, let j = documents[di].slides.firstIndex(where: { $0.id == before }) { at = j }
        documents[di].slides.insert(copy, at: at)
        persist(di)
        return copy.id
    }

    /// Nouvelle page vierge juste avant une page.
    @discardableResult
    func addBlankPage(to docID: UUID, before: UUID, paper: PaperStyle) -> UUID? {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == before }) else { return nil }
        var slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false, text: "",
                          ocrText: "", createdAt: .now, version: 0, paper: paper.rawValue)
        if documents[i].landscape == true { slide.landscape = true }
        documents[i].slides.insert(slide, at: j)
        persist(i)
        return slide.id
    }

    func setBookmark(_ on: Bool, page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].bookmarked = on ? true : nil
        persist(i)
    }

    /// Nouveau carnet contenant une copie d'une page (« ouvrir dans un nouvel onglet »).
    func newDocument(copying slideID: UUID, from src: UUID, title: String) -> UUID? {
        guard let srcDoc = document(src) else { return nil }
        let doc = ScanDocument(id: UUID(), title: title, createdAt: .now, updatedAt: .now, slides: [],
                               coverHex: srcDoc.coverHex, folderID: srcDoc.folderID,
                               defaultPaper: srcDoc.defaultPaper, defaultTone: srcDoc.defaultTone)
        documents.append(doc)
        persist(documents.count - 1)
        guard copyPage(slideID, from: src, to: doc.id) != nil else { return nil }
        return doc.id
    }

    /// Enregistre une image libre (le placement est géré par le carnet).
    func writePageImage(_ image: UIImage, id: UUID, in docID: UUID) throws {
        guard !hasInkReadIssue(for: docID), !newerFormat.contains(docID),
              index(docID) != nil else { throw CocoaError(.fileWriteNoPermission) }
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { throw CocoaError(.fileWriteUnknown) }
        let s = min(1, 1800 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        // Le nom historique -img.jpg est conservé pour les archives/sync ; UIImage détecte le format réel.
        // PNG sans perte d'alpha si la source peut être transparente, JPEG sinon.
        let alpha = image.cgImage?.alphaInfo
        let opaque = alpha == CGImageAlphaInfo.none || alpha == CGImageAlphaInfo.noneSkipFirst || alpha == CGImageAlphaInfo.noneSkipLast
        let data = opaque ? resized.jpegData(compressionQuality: 0.88) : resized.pngData()
        try SyncIO.writeMedia(data, to: pageImageURL(docID, id))
    }

    /// Enregistre l'encre, les zones de texte et les images libres de plusieurs pages en une fois.
    /// Renvoie les pages dont l'encre a été fusionnée avec celle d'un autre appareil (à recharger).
    @discardableResult
    func saveNotes(_ docID: UUID, _ notes: [UUID: PageNotes]) -> Set<UUID> {
        finishAsyncInkWrite()
        guard recoverPendingBatch(docID) else { return [] }
        guard let i = index(docID), !newerFormat.contains(docID) else { return [] }
        guard !hasInkReadIssue(for: docID) else {
            reportError("Encre indisponible : aucune modification d'encre n'a été enregistrée. Réessaie la lecture.")
            return []
        }
        let dir = folder(docID)
        let previouslyPending = hasPendingWrites(for: docID)
        let positions = scopedPagePositions(Set(notes.keys), in: i) ?? Array(documents[i].slides.indices)
        var changed = Set<UUID>()
        var merged = Set<UUID>()
        for j in positions {
            let id = documents[i].slides[j].id
            guard let n = notes[id] else { continue }
            let url = drawingURL(docID, id)
            let dirty = n.inkDirty || pendingInk[docID]?[id] != nil
            let oursData = dirty ? n.drawing.dataRepresentation() : nil
            let oursHash = n.drawing.strokes.isEmpty ? "" : (oursData.map(SyncIO.hash) ?? "")
            let baseHash = bases[docID]?.pages[id]?.inkHash ?? ""
            if dirty, oursHash != (inkHashes[id] ?? baseHash) || pendingInk[docID]?[id] != nil {
                do {
                    try PageWriteJournal.recover(notebook: dir, page: id)
                    guard let base = bases[docID]?.pages[id],
                          let pageBytes = try CoordinatedPairJournal.readExisting(SyncIO.pageURL(dir, id))
                    else { throw CocoaError(.fileReadNoSuchFile) }
                    let disk = try JSONDecoder().decode(StoredPage.self, from: pageBytes)
                    guard disk.slide.id == id else { throw CocoaError(.fileReadCorruptFile) }
                    let oldInk = try CoordinatedPairJournal.readExisting(url)
                    let remote = try InkRevisionStore.verifyMirror(oldInk, page: disk)
                    // Ancien client : une empreinte vidée peut précéder le dessin iCloud.
                    if disk.inkSnapshotHash == nil, disk.inkHash.isEmpty, !baseHash.isEmpty, !remote.strokes.isEmpty {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    var final = n.drawing
                    let baseDrawing = bases[docID]?.baseInk[id] ?? PKDrawing()
                    if disk.rev != base.rev, !EditorInkEquality.same(baseDrawing, remote) {
                        final = Merge.ink(base: baseDrawing, ours: n.drawing, theirs: remote)
                        merged.insert(id)
                    }
                    let bytes = final.dataRepresentation()
                    let hash = final.strokes.isEmpty ? "" : SyncIO.hash(bytes)
                    var next = documents[i].slides[j]
                    next.textBoxes = n.boxes
                    next.photos = n.photos
                    next.images = n.images
                    if disk.rev != base.rev {
                        next = Merge.slide(base: base.slide, ours: next, theirs: disk.slide)
                        merged.insert(id)
                    }
                    var record = StoredPage(slide: next, inkHash: hash, rev: SyncIO.newRev(),
                                            device: SyncIO.deviceID, modified: .now)
                    record.inkSnapshotHash = InkRevisionStore.digest(bytes)
                    let receipt = try PageWriteJournal.commit(notebook: dir, page: id, beforeInk: oldInk,
                                                               beforePage: pageBytes, afterInk: bytes, afterPage: record)
                    // La paire a été confirmée : seulement maintenant publier la nouvelle base.
                    setStoredSlide(next, at: j, in: i)
                    bases[docID]?.pages[id] = record
                    bases[docID]?.seen[id.uuidString + ".json"] = receipt
                    inkHashes[id] = hash
                    bases[docID]?.baseInk[id] = final
                    pendingInk[docID]?[id] = nil
                    if pendingInk[docID]?.isEmpty == true { pendingInk[docID] = nil }
                    changed.insert(id)
                    continue
                } catch {
                    pendingInk[docID, default: [:]][id] = n.drawing
                    failedDocuments.insert(docID)
                    reportError("Enregistrement de l'encre interrompu. Le tracé reste en mémoire ; la reprise du journal sera vérifiée avant toute nouvelle écriture.")
                }
            }
            let previous = documents[i].slides[j]
            var next = previous
            next.textBoxes = n.boxes
            // Un média peut être déplacé sur une autre page ou restauré par Annuler.
            next.photos = n.photos
            next.images = n.images
            if previous != next {
                setStoredSlide(next, at: j, in: i)
                changed.insert(id)
            }
        }
        if !changed.isEmpty || failedDocuments.contains(docID) {
            persist(i, changedPages: previouslyPending ? nil : changed)
        }
        return failedDocuments.contains(docID) ? [] : merged
    }

    func setPaper(_ paper: PaperStyle?, tone: PaperTone?, page slideID: UUID, in docID: UUID,
                  rememberForNewPages: Bool = false) {
        guard let i = index(docID) else { return }
        var next = documents[i]
        guard next.changePagePaper(paper, tone: tone, pageID: slideID,
                                   rememberForNewPages: rememberForNewPages) else { return }
        documents[i] = next
        persist(i)
    }

    @discardableResult
    func updateSlide(in docID: UUID, model: ReviewModel) -> Bool {
        guard let i = index(docID), let sid = model.slideID,
              let j = documents[i].slides.firstIndex(where: { $0.id == sid }),
              !newerFormat.contains(docID), !hasInkReadIssue(for: docID) else {
            reportError("Page indisponible en écriture. Réessaie après la synchronisation.")
            return false
        }
        do {
            let old = documents[i].slides[j]
            let entries = try reviewFiles(docID: docID, slideID: sid, model: model, existing: old)
            return try SyncIO.commitMedia(entries) {
                var next = old
                next.quad = model.quad
                next.enhance = model.enhance
                next.text = model.text
                next.ocrText = model.ocrText
                next.blocks = model.blocks
                next.version += 1 // Invalide aussi un rognage réencodé à géométrie identique.
                documents[i].slides[j] = next
                persist(i)
                return !hasPendingWrites(for: docID)
            }
        } catch {
            reportError("Impossible d'enregistrer la page : " + error.localizedDescription)
            return false
        }
    }

    func deleteSlide(_ slideID: UUID, in docID: UUID) {
        guard let i = index(docID), documents[i].slides.contains(where: { $0.id == slideID }) else { return }
        bases[docID]?.deleted.insert(slideID)
        documents[i].slides.removeAll { $0.id == slideID }
        persist(i)
    }

    private func copyCommittedInk(from source: UUID, page: UUID, to destination: UUID,
                                  target: UUID, created: inout [URL]) throws {
        guard !hasPendingWrites(for: source), !hasInkReadIssue(for: source) else { throw CocoaError(.fileReadUnknown) }
        let mirror = drawingURL(source, page)
        let expected = bases[source]?.pages[page]?.inkHash ?? inkHashes[page] ?? ""
        let bytes: Data?
        if let snapshot = bases[source]?.pages[page]?.inkSnapshotHash {
            bytes = try InkRevisionStore.committed(mirror: mirror, legacyHash: expected, snapshotHash: snapshot).bytes
        } else {
            bytes = try CoordinatedPairJournal.readExisting(mirror)
            if let bytes { _ = try SyncIO.verifiedDrawing(bytes, expectedHash: expected) }
            else if !expected.isEmpty { throw CocoaError(.fileReadNoSuchFile) }
        }
        if let bytes {
            let url = drawingURL(destination, target)
            try SyncIO.writeData(bytes, to: url)
            created.append(url)
        }
    }

}
