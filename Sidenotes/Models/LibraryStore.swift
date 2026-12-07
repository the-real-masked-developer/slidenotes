import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension UTType {
    /// Format natif : un cahier complet, réimportable et modifiable.
    static let sidenotes = UTType(exportedAs: "com.monnom.sidenotes.notebook")
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case native, pdf, png, goodnotes
    var id: String { rawValue }
    var label: String {
        switch self {
        case .native: return "Cahier Sidenotes (modifiable)"
        case .pdf: return "PDF"
        case .png: return "Images PNG"
        case .goodnotes: return "Goodnotes (bêta)"
        }
    }
    var icon: String {
        switch self {
        case .native: return "square.and.pencil"
        case .pdf: return "doc.richtext"
        case .png: return "photo.on.rectangle"
        case .goodnotes: return "book.closed"
        }
    }
}

/// Archive du format natif : le document + tous ses fichiers (encodés en base64 dans le JSON).
struct NotebookArchive: Codable {
    var format = "sidenotes-notebook"
    var version = 1
    var document: ScanDocument
    var files: [String: Data]
}

/// Chemins des fichiers (utilisables hors du fil principal).
struct LibraryPaths: Sendable {
    let root: URL
    func folder(_ docID: UUID) -> URL { root.appendingPathComponent(docID.uuidString, isDirectory: true) }
    func original(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-original") }
    func cropped(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-slide.jpg") }
    func drawing(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-drawing.pk") }
    func blockImage(_ d: UUID, _ b: UUID) -> URL { folder(d).appendingPathComponent("\(b.uuidString)-block.jpg") }
    func pageImage(_ d: UUID, _ i: UUID) -> URL { folder(d).appendingPathComponent("\(i.uuidString)-img.jpg") }
    func photoOriginal(_ d: UUID, _ p: UUID) -> URL { folder(d).appendingPathComponent("\(p.uuidString)-photo-original") }
    func photoCropped(_ d: UUID, _ p: UUID) -> URL { folder(d).appendingPathComponent("\(p.uuidString)-photo.jpg") }
    func pdfPage(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-page.pdf") }

    /// Tous les fichiers d'une page, indexés par leur nom.
    func files(_ d: UUID, _ slide: Slide) -> [String: URL] {
        var urls = [original(d, slide.id), cropped(d, slide.id), drawing(d, slide.id)]
        if slide.isPDF { urls.append(pdfPage(d, slide.id)) }
        urls += slide.blocks.filter { $0.kind == .image }.map { blockImage(d, $0.id) }
        urls += slide.images.map { pageImage(d, $0.id) }
        urls += slide.photos.flatMap { [photoOriginal(d, $0.id), photoCropped(d, $0.id)] }
        return Dictionary(urls.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Contenu affichable d'une page. `load` permet de mettre les images en cache.
    func content(_ slide: Slide, in doc: ScanDocument, load: (URL) -> UIImage?) -> PageContent {
        let paper = PaperSpec.of(slide, in: doc)
        var blockImages: [UUID: UIImage] = [:]
        for b in slide.blocks where b.kind == .image { blockImages[b.id] = load(blockImage(doc.id, b.id)) }
        var imageFiles: [UUID: UIImage] = [:]
        for img in slide.images { imageFiles[img.id] = load(pageImage(doc.id, img.id)) }
        var photoFiles: [UUID: UIImage] = [:]
        for ph in slide.photos { photoFiles[ph.id] = load(photoCropped(doc.id, ph.id)) }
        var c = PageContent(cropped: slide.hasPhoto ? load(cropped(doc.id, slide.id)) : nil,
                           text: slide.text, blocks: slide.blocks, blockImages: blockImages,
                           paper: paper.style, tone: paper.tone,
                           cover: slide.isCover ? CoverInfo(title: doc.title, colorHex: doc.coverHex ?? "#5856D6",
                                                            date: doc.createdAt) : nil,
                           images: slide.images, imageFiles: imageFiles,
                           photos: slide.photos, photoFiles: photoFiles)
        c.width = slide.pageWidth
        c.minHeight = slide.pageMinHeight
        c.richText = slide.isKeyboard ? RichText.decode(slide.richText) : nil
        c.keyboardMargin = RichText.pageMargin(slide.keyboardMargin)
        c.cover?.font = doc.coverFont
        c.cover?.style = doc.coverStyle
        c.cover?.label = doc.coverLabel
        if slide.isPDF { c.pdfPage = PDFPageCache.page(pdfPage(doc.id, slide.id)) }
        c.tables = slide.tables ?? []
        c.lecture = slide.lecture
        c.lectureNoteAppearance = doc.lectureNoteAppearance
        c.lectureNoteOverrides = slide.lectureNoteOverrides ?? [:]
        return c
    }
}

/// Notes d'une page à enregistrer.
struct PageNotes {
    var drawing: PKDrawing
    var boxes: [TextBox]
    var images: [PageImage]
    var photos: [SlidePhoto]
    var inkDirty = true          // faux : encre identique au dernier enregistrement (rien à sérialiser)
}

@MainActor @Observable
final class LibraryStore {
    private(set) var documents: [ScanDocument] = []
    private var folderRecords: [LibraryFolder] = []
    /// Les autres écrans (favoris, déplacement, création) ne voient que les dossiers actifs.
    var folders: [LibraryFolder] { folderRecords.filter { !folderIsTrashed($0.id) } }
    private(set) var persistenceError: String?
    @ObservationIgnored private var failedDocuments: Set<UUID> = []
    /// Carnets écrits par une version plus récente de Sidenotes : lecture seule ici (rien n'est réécrit, rien n'est perdu).
    private(set) var newerFormat: Set<UUID> = []
    @ObservationIgnored private var pendingInk: [UUID: [UUID: PKDrawing]] = [:]
    @ObservationIgnored private var foldersDirty = false
    var hasPendingWrites: Bool { !failedDocuments.isEmpty || !pendingInk.isEmpty || foldersDirty }
    func hasPendingWrites(for docID: UUID) -> Bool {
        failedDocuments.contains(docID) || pendingInk[docID]?.isEmpty == false
    }
    func reportError(_ message: String) { persistenceError = message }
    func dismissError() { persistenceError = nil }
    var openNotebookID: UUID?                    // carnet ouvert (pas de rechargement disque pendant l'édition)

    /// État « tel que lu / écrit » de chaque carnet : base des fusions avec l'autre appareil.
    private struct DocBase {
        var meta: StoredNotebook
        var pages: [UUID: StoredPage]
        var deleted: Set<UUID> = []              // pages supprimées ici, pas encore propagées
        var baseInk: [UUID: PKDrawing] = [:]     // encre telle que lue (pour fusionner)
        var seen: [String: Date] = [:]           // dates de modification vues (détection des changements)
    }
    @ObservationIgnored private var bases: [UUID: DocBase] = [:]
    @ObservationIgnored private var inkHashes: [UUID: String] = [:]
    private let exportsURL = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
    static let trashDays = 30

    init() {
        load()
    }

    // MARK: Chemins

    var paths: LibraryPaths { LibraryPaths(root: StorageManager.shared.root) }
    var root: URL { StorageManager.shared.root }
    func folder(_ docID: UUID) -> URL { paths.folder(docID) }
    func originalURL(_ d: UUID, _ s: UUID) -> URL { paths.original(d, s) }
    func croppedURL(_ d: UUID, _ s: UUID) -> URL { paths.cropped(d, s) }
    func drawingURL(_ d: UUID, _ s: UUID) -> URL { paths.drawing(d, s) }
    func blockImageURL(_ d: UUID, _ b: UUID) -> URL { paths.blockImage(d, b) }
    func pageImageURL(_ d: UUID, _ i: UUID) -> URL { paths.pageImage(d, i) }
    private func indexURL(_ docID: UUID) -> URL { folder(docID).appendingPathComponent("document.json") }
    private var foldersURL: URL { root.appendingPathComponent("folders.json") }

    /// Carnets actifs (hors corbeille).
    var activeDocuments: [ScanDocument] { documents.filter { $0.deletedAt == nil && !folderIsTrashed($0.folderID) } }
    var sortedDocuments: [ScanDocument] { activeDocuments.sorted { $0.updatedAt > $1.updatedAt } }
    var trashedDocuments: [ScanDocument] {
        documents.filter { $0.deletedAt != nil && !folderIsTrashed($0.folderID) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }
    func document(_ id: UUID) -> ScanDocument? { documents.first { $0.id == id } }
    private func index(_ id: UUID) -> Int? { documents.firstIndex { $0.id == id } }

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
        SyncIO.resolveConflicts(in: dir)
        StorageManager.requestDownloads(in: SyncIO.pagesDir(dir))
        guard var meta = SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir)) else { return nil }
        if NotebookFormat.canWrite(stored: meta.format) { newerFormat.remove(meta.id) } else { newerFormat.insert(meta.id) }
        var pages: [UUID: StoredPage] = [:]
        if let legacy = meta.slides {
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
    private func persist(_ i: Int) {
        guard !newerFormat.contains(documents[i].id) else { return }   // version plus récente : lecture seule
        documents[i].updatedAt = .now
        let doc = documents[i]
        failedDocuments.insert(doc.id)
        guard pendingInk[doc.id]?.isEmpty != false else { return }
        let dir = folder(doc.id)
        let fm = FileManager.default
        do { try fm.createDirectory(at: SyncIO.pagesDir(dir), withIntermediateDirectories: true) }
        catch { reportError("Enregistrement impossible : " + error.localizedDescription); return }
        var base = bases[doc.id] ?? DocBase(meta: StoredNotebook(doc, rev: ""), pages: [:])

        // 1) Pages modifiées
        for (j, slide) in doc.slides.enumerated() {
            let b = base.pages[slide.id]
            let hash = inkHashes[slide.id] ?? b?.inkHash ?? ""
            if let b, b.slide == slide, b.inkHash == hash { continue }
            var record = StoredPage(slide: slide, inkHash: hash, rev: SyncIO.newRev(), device: SyncIO.deviceID, modified: .now)
            let url = SyncIO.pageURL(dir, slide.id)
            if let b, let disk = SyncIO.read(StoredPage.self, at: url), disk.rev != b.rev {
                record.slide = Merge.slide(base: b.slide, ours: slide, theirs: disk.slide)
                if hash == b.inkHash { record.inkHash = disk.inkHash }
            }
            guard SyncIO.write(record, to: url) else {
                bases[doc.id] = base
                reportError("Enregistrement d'une page impossible. Les modifications restent en mémoire ; réessaie avant de fermer l'app.")
                return
            }
            documents[i].slides[j] = record.slide
            base.pages[slide.id] = record
            inkHashes[slide.id] = record.inkHash
        }

        // 2) Pages supprimées ici (sauf si l'autre appareil les a modifiées entre-temps : on les garde)
        let deleted = base.deleted
        for id in deleted {
            let url = SyncIO.pageURL(dir, id)
            if let b = base.pages[id], let disk = SyncIO.read(StoredPage.self, at: url), disk.rev != b.rev {
                documents[i].slides.append(disk.slide)
                base.pages[id] = disk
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
            }
        }
        // 3) Métadonnées et ordre des pages
        var meta = StoredNotebook(documents[i], rev: SyncIO.newRev())
        meta.pageOrder = Self.order(ours: documents[i].slides.map(\.id), base: base.meta.pageOrder, deleted: deleted)
        if !base.meta.rev.isEmpty, let disk = SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir)), disk.rev != base.meta.rev {
            var merged = Merge.meta(base: base.meta, ours: meta, theirs: disk, deleted: deleted)
            merged.rev = meta.rev
            merged.device = meta.device
            merged.slides = nil
            meta = merged
            meta.apply(to: &documents[i])
            let byID = Dictionary(documents[i].slides.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            documents[i].slides = meta.pageOrder.compactMap { byID[$0] }
                + documents[i].slides.filter { !meta.pageOrder.contains($0.id) }
        }
        guard SyncIO.write(meta, to: SyncIO.metaURL(dir)) else {
            bases[doc.id] = base
            reportError("Enregistrement du carnet impossible. Réessaie avant de fermer l'app.")
            return
        }
        base.deleted = []
        base.meta = meta
        base.seen = seenDates(dir)
        bases[doc.id] = base
        failedDocuments.remove(doc.id)
        if !hasPendingWrites { persistenceError = nil }
        BackupManager.shared.schedule(doc.id)   // sauvegarde .sidenotes automatique (différée)
    }

    /// Mon ordre de pages, en gardant à leur place les pages connues mais pas encore téléchargées.
    private static func order(ours: [UUID], base: [UUID], deleted: Set<UUID>) -> [UUID] {
        var result = ours
        for (k, id) in base.enumerated() where !result.contains(id) && !deleted.contains(id) {
            let prev = base[..<k].last { result.contains($0) }
            if let prev, let j = result.firstIndex(of: prev) { result.insert(id, at: j + 1) } else { result.insert(id, at: 0) }
        }
        return result
    }

    // MARK: Synchronisation pendant l'édition

    /// Un autre appareil a-t-il modifié ce carnet depuis la dernière lecture ?
    func hasRemoteChanges(_ docID: UUID) -> Bool {
        guard let base = bases[docID] else { return false }
        let dir = folder(docID)
        SyncIO.resolveConflicts(in: dir)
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
        guard !failedDocuments.contains(docID), pendingInk[docID]?.isEmpty != false else { return }
        guard let i = index(docID), let r = readNotebook(folder(docID)) else { return }
        documents[i] = r.0
        bases[docID] = r.1
    }

    /// Lit l'encre d'une page et la retient comme base de fusion.
    func loadInk(_ docID: UUID, _ slideID: UUID) -> PKDrawing {
        if let drawing = pendingInk[docID]?[slideID] { return drawing }
        let d = (try? Data(contentsOf: drawingURL(docID, slideID))).flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        bases[docID]?.baseInk[slideID] = d
        return d
    }

    func othersEditing(_ docID: UUID) -> [String] { SyncIO.othersPresent(in: folder(docID)) }
    func announcePresence(_ docID: UUID) { SyncIO.announce(in: folder(docID)) }
    func leavePresence(_ docID: UUID) { SyncIO.leave(folder(docID)) }

    private func saveFolders() {
        foldersDirty = !SyncIO.write(folderRecords, to: foldersURL)
        if foldersDirty { reportError("Impossible d'enregistrer les dossiers. Réessaie avant de fermer l'app.") }
    }

    func retryPendingWrites() {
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

    // MARK: Emplacement (iCloud Drive / cet appareil)

    /// Déplace (copie) la bibliothèque vers le dossier choisi et l'utilise désormais.
    /// Si ce dossier contient déjà une bibliothèque (autre appareil, réinstallation), les deux sont fusionnées.
    func moveLibrary(to picked: URL) throws {
        retryPendingWrites()
        guard !hasPendingWrites else { throw CocoaError(.fileWriteUnknown) }
        guard openNotebookID == nil else { throw NSError(domain: "Sidenotes.Storage", code: 3, userInfo: [NSLocalizedDescriptionKey: "Ferme le carnet avant de changer l'emplacement de la bibliothèque."]) }
        let oldRoot = root
        guard !BackupManager.shared.isRunning else { throw CocoaError(.fileWriteUnknown) }
        _ = try StorageManager.shared.connect(to: picked) { newRoot in
            if oldRoot.standardizedFileURL != newRoot.standardizedFileURL { try mergeLibrary(from: oldRoot, into: newRoot) }
        }
        load()
        SettingsMirror.restoreIfNeeded()
        SettingsMirror.save()
    }

    func moveLibraryToDevice() throws {
        retryPendingWrites()
        guard !hasPendingWrites else { throw CocoaError(.fileWriteUnknown) }
        guard openNotebookID == nil else { throw NSError(domain: "Sidenotes.Storage", code: 3, userInfo: [NSLocalizedDescriptionKey: "Ferme le carnet avant de changer l'emplacement de la bibliothèque."]) }
        guard !BackupManager.shared.isRunning else { throw CocoaError(.fileWriteUnknown) }
        let oldRoot = root
        let local = StorageManager.shared.localRoot
        if oldRoot.standardizedFileURL != local.standardizedFileURL { try mergeLibrary(from: oldRoot, into: local) }
        StorageManager.shared.useLocal()
        load()
    }

    private func mergeLibrary(from source: URL, into dest: URL) throws {
        let fm = FileManager.default
        let src = source.standardizedFileURL.resolvingSymlinksInPath().path
        let dst = dest.standardizedFileURL.resolvingSymlinksInPath().path
        if src == dst { return }
        guard !dst.hasPrefix(src + "/"), !src.hasPrefix(dst + "/") else {
            throw NSError(domain: "Sidenotes.Storage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Choisis un dossier distinct de la bibliothèque actuelle."])
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var operationError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], writingItemAt: dest, options: [], error: &coordinationError) { from, to in
            do {
                let items = try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isDirectoryKey])
                // Ne jamais écraser un carnet existant ni basculer sur une copie partielle.
                let dirs = try items.filter { item in
                    guard UUID(uuidString: item.lastPathComponent) != nil else { return false }
                    return try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                }
                let decoder = JSONDecoder()
                func folders(at root: URL) throws -> [LibraryFolder] {
                    let url = root.appendingPathComponent("folders.json")
                    guard fm.fileExists(atPath: url.path) else { return [] }
                    return try decoder.decode([LibraryFolder].self, from: Data(contentsOf: url))
                }
                let a = try folders(at: from), b = try folders(at: to)
                for item in dirs {
                    let target = to.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                    if fm.fileExists(atPath: target.path),
                       !fm.contentsEqual(atPath: item.path, andPath: target.path) {
                        throw NSError(domain: "Sidenotes.Storage", code: 2, userInfo: [NSLocalizedDescriptionKey: "Le dossier contient une autre version d'un carnet. Aucun carnet n'a été remplacé. Choisis un dossier distinct pour conserver les deux bibliothèques."])
                    }
                }
                for item in dirs {
                    let target = to.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                    if !fm.fileExists(atPath: target.path) {
                        let staging = to.appendingPathComponent(".migration-" + UUID().uuidString, isDirectory: true)
                        defer { try? fm.removeItem(at: staging) }
                        try fm.copyItem(at: item, to: staging)
                        guard fm.contentsEqual(atPath: item.path, andPath: staging.path) else { throw CocoaError(.fileReadCorruptFile) }
                        try fm.moveItem(at: staging, to: target)
                    }
                }
                let merged = b + a.filter { f in !b.contains { $0.id == f.id } }
                try JSONEncoder().encode(merged).write(to: to.appendingPathComponent("folders.json"), options: .atomic)
            } catch { operationError = error }
        }
        if let error = coordinationError { throw error }
        if let error = operationError { throw error }
    }

    // MARK: Archive .sidenotes

    func archiveData(_ docID: UUID) async throws -> Data {
        guard !failedDocuments.contains(docID), pendingInk[docID]?.isEmpty != false else { throw CocoaError(.fileWriteUnknown) }
        guard let doc = document(docID) else { throw CocoaError(.fileNoSuchFile) }
        let present = Set(doc.slides.map(\.id))
        guard bases[docID]?.meta.pageOrder.allSatisfy({ present.contains($0) }) != false else { throw CocoaError(.fileReadUnknown) }
        return try await archiveData(of: doc)
    }

    private func archiveData(of doc: ScanDocument) async throws -> Data {
        guard !newerFormat.contains(doc.id) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let p = paths
        let urls = doc.slides.flatMap { p.files(doc.id, $0).map { ($0.key, $0.value) } }
        let required = Set(doc.slides.flatMap { slide -> [URL] in
            var files = slide.hasPhoto ? [p.cropped(doc.id, slide.id), p.original(doc.id, slide.id)] : []
            if slide.isPDF { files.append(p.pdfPage(doc.id, slide.id)) }
            if !(inkHashes[slide.id] ?? "").isEmpty { files.append(p.drawing(doc.id, slide.id)) }
            files += slide.blocks.filter { $0.kind == .image }.map { p.blockImage(doc.id, $0.id) }
            files += slide.images.map { p.pageImage(doc.id, $0.id) }
            files += slide.photos.flatMap { [p.photoCropped(doc.id, $0.id), p.photoOriginal(doc.id, $0.id)] }
            return files
        }.map(\.lastPathComponent))
        return try await Task.detached(priority: .utility) {
            var files: [String: Data] = [:]
            for (name, url) in urls {
                if required.contains(name) || FileManager.default.fileExists(atPath: url.path) {
                    let data = try Data(contentsOf: url)
                    if required.contains(name), data.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                    files[name] = data
                }
            }
            return try JSONEncoder().encode(NotebookArchive(version: 2, document: doc, files: files))
        }.value
    }

    // MARK: Carnets

    /// Nouveau carnet : avec ou sans page de couverture, papier par défaut choisi.
    @discardableResult
    func createDocument(title: String? = nil, cover: Bool = false, coverHex: String = Swatches.covers[0],
                        paper: PaperStyle = .defaultStyle, tone: PaperTone = .defaultTone,
                        folderID: UUID? = nil, coverFont: String? = nil, landscape: Bool = false,
                        horizontal: Bool = false, coverStyle: String? = nil, coverLabel: String? = nil,
                        lectureTemplate: LectureTemplate? = nil, lectureAppearance: LectureNoteAppearance? = nil) -> ScanDocument {
        let t = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var doc = ScanDocument(id: UUID(),
                               title: t.isEmpty ? "Cours du " + Date.now.formatted(.dateTime.day().month(.wide).year()) : t,
                               createdAt: .now, updatedAt: .now, slides: [], coverHex: coverHex, folderID: folderID,
                               defaultPaper: paper.rawValue, defaultTone: tone.rawValue)
        doc.coverFont = coverFont
        if cover {
            doc.coverStyle = coverStyle
            doc.coverLabel = coverLabel
        }
        doc.lectureTemplate = lectureTemplate
        if lectureTemplate != nil {
            doc.lectureNoteAppearance = lectureAppearance ?? LectureTemplate.legacyNoteAppearance
        }
        doc.pressureCurve = PressureCurve.storedDefault.values
        if landscape { doc.landscape = true }
        if horizontal { doc.horizontal = true }
        if cover {
            doc.slides.append(Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                                    text: "", ocrText: "", createdAt: .now, version: 0, isCover: true))
        }
        // Page « Écriture clavier » marquée comme telle (sinon la zone d'écriture au clavier ne s'ouvrait pas).
        var firstPage = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                              text: "", ocrText: "", createdAt: .now, version: 0,
                              paper: paper == .keyboard ? paper.rawValue : nil,
                              landscape: landscape ? true : nil)
        if let lectureTemplate {
            firstPage.lecture = lectureTemplate
            firstPage.landscape = lectureTemplate.landscape ? true : nil
            if firstPage.paper == PaperStyle.keyboard.rawValue { firstPage.paper = PaperStyle.lined.rawValue }
        }
        doc.slides.append(firstPage)
        // Les réglages de création sont complets avant la première écriture coordonnée.
        documents.append(doc)
        persist(documents.count - 1)
        return documents.first(where: { $0.id == doc.id }) ?? doc
    }

    /// Réessaie le même carnet, sans créer un autre UUID ni supprimer les données en attente.
    func retryNotebookCreation(_ id: UUID) -> Bool {
        guard let i = index(id), !newerFormat.contains(id) else { return false }
        if hasPendingWrites(for: id) { persist(i) }
        return !hasPendingWrites(for: id)
    }

    /// Carnets « Écriture clavier » créés avant le correctif : leurs pages vierges sans papier propre
    /// (affichées comme pages clavier) deviennent de vraies pages clavier. Rien n'est effacé.
    func repairKeyboardPages(_ docID: UUID) {
        guard let i = index(docID), documents[i].defaultPaper == PaperStyle.keyboard.rawValue else { return }
        var changed = false
        for k in documents[i].slides.indices {
            let s = documents[i].slides[k]
            guard s.paper == nil, !s.isCover, !s.isPDF, !s.hasPhoto, s.photos.isEmpty, s.images.isEmpty,
                  s.textBoxes.isEmpty, s.blocks.isEmpty, (s.tables ?? []).isEmpty else { continue }
            documents[i].slides[k].paper = PaperStyle.keyboard.rawValue
            changed = true
        }
        if changed { persist(i) }
    }

    func rename(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = index(id), !t.isEmpty else { return }
        documents[i].title = t
        persist(i)
    }

    func setCover(_ hex: String, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].coverHex = hex
        persist(i)
    }

    func setDefaultPaper(_ paper: PaperStyle, tone: PaperTone, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].defaultPaper = paper.rawValue
        documents[i].defaultTone = tone.rawValue
        persist(i)
    }

    func hasCoverPage(_ docID: UUID) -> Bool { document(docID)?.slides.first?.isCover ?? false }

    func setCoverPage(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        if on, !(documents[i].slides.first?.isCover ?? false) {
            documents[i].slides.insert(Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                                             text: "", ocrText: "", createdAt: .now, version: 0, isCover: true), at: 0)
        } else if !on {
            documents[i].slides.removeAll { $0.isCover }
        }
        persist(i)
    }

    // MARK: Corbeille (30 jours)

    func deleteDocument(_ id: UUID) {
        guard let i = index(id) else { return }
        documents[i].deletedAt = .now
        persist(i)
    }

    func restoreDocument(_ id: UUID) {
        guard let i = index(id) else { return }
        documents[i].deletedAt = nil
        persist(i)
    }

    func deletePermanently(_ id: UUID) {
        do {
            try FileManager.default.removeItem(at: folder(id))
            documents.removeAll { $0.id == id }
            failedDocuments.remove(id)
            pendingInk[id] = nil
        } catch { reportError("Suppression impossible : " + error.localizedDescription) }
    }

    private func purgeTrash() {
        let limit = Date.now.addingTimeInterval(-Double(Self.trashDays) * 86_400)
        for doc in documents where (doc.deletedAt ?? .distantFuture) < limit { deletePermanently(doc.id) }
    }

    // MARK: Dossiers

    func subfolders(of parent: UUID?) -> [LibraryFolder] {
        folders.filter { $0.parentID == parent }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func documents(in folderID: UUID?) -> [ScanDocument] { sortedDocuments.filter { $0.folderID == folderID } }
    func folder(id: UUID) -> LibraryFolder? { folderRecords.first { $0.id == id } }

    private func folderIsTrashed(_ id: UUID?) -> Bool {
        FolderHierarchy.hasAncestor(id, parent: { self.folder(id: $0)?.parentID },
                                    matches: { self.folder(id: $0)?.deletedAt != nil })
    }

    var trashedFolders: [LibraryFolder] {
        folderRecords.filter { $0.deletedAt != nil && !folderIsTrashed($0.parentID) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    @discardableResult
    func trashItems(documents ids: Set<UUID>, folders folderIDs: Set<UUID>) -> Bool {
        retryPendingWrites()
        guard !hasPendingWrites else { return false }
        let now = Date.now
        // Une seule mutation des métadonnées des dossiers. Aucun carnet ni sous-dossier
        // n'est déplacé ou modifié par la mise à la corbeille de son parent.
        let roots = folderIDs.filter { id in
            !folderIsTrashed(id) && !FolderHierarchy.hasAncestor(folder(id: id)?.parentID,
                parent: { self.folder(id: $0)?.parentID }, matches: { folderIDs.contains($0) })
        }
        let previous = folderRecords
        for i in folderRecords.indices where roots.contains(folderRecords[i].id) {
            folderRecords[i].deletedAt = now
        }
        if previous != folderRecords {
            saveFolders()
            if foldersDirty {
                folderRecords = previous
                foldersDirty = false
                return false
            }
        }
        // Un carnet déjà masqué par un dossier sélectionné n'a pas de tombstone
        // indépendant : restaurer le dossier restaure son contenu à l'identique.
        for id in ids {
            guard let doc = document(id), doc.deletedAt == nil, !folderIsTrashed(doc.folderID) else { continue }
            deleteDocument(id)
        }
        return !hasPendingWrites
    }

    func restoreFolder(_ id: UUID) {
        retryPendingWrites()
        guard !hasPendingWrites else { return }
        guard let i = folderRecords.firstIndex(where: { $0.id == id }),
              folderRecords[i].deletedAt != nil else { return }
        let previous = folderRecords
        folderRecords[i].deletedAt = nil
        saveFolders()
        if foldersDirty { folderRecords = previous; foldersDirty = false }
    }

    /// Retrait définitif d'un dossier uniquement après confirmation explicite.
    /// Ne pas lancer un effacement récursif automatique sur des données iCloud
    /// potentiellement non téléchargées. Un carnet non relu bloque l'opération.
    func deleteTrashedFolderPermanently(_ id: UUID) {
        guard trashedFolders.contains(where: { $0.id == id }) else { return }
        retryPendingWrites()
        guard !hasPendingWrites, persistenceError == nil else {
            reportError("La bibliothèque doit être entièrement disponible avant de supprimer ce dossier.")
            return
        }
        let subtree = Set(folderRecords.filter { f in
            FolderHierarchy.hasAncestor(f.id, parent: { self.folder(id: $0)?.parentID }, matches: { $0 == id })
        }.map(\.id))
        let children = documents.filter { $0.folderID.map(subtree.contains) == true }.map(\.id)
        // Vérifier tous les répertoires physiques : un document qui n'a pas été
        // chargé pourrait appartenir au dossier. Ne jamais le rendre orphelin.
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
              Set(entries.compactMap { UUID(uuidString: $0.lastPathComponent) }).isSubset(of: Set(documents.map(\.id))),
              children.allSatisfy({ !newerFormat.contains($0) }) else {
            reportError("Certains carnets ne sont pas disponibles. Aucun dossier n'a été supprimé.")
            return
        }
        for child in children { deletePermanently(child) }
        guard children.allSatisfy({ document($0) == nil }) else { return }
        folderRecords.removeAll { subtree.contains($0.id) }
        saveFolders()
    }

    /// Chemin « Parent › Enfant » (pour les menus de déplacement).
    func folderPath(_ f: LibraryFolder) -> String {
        var names = [f.name]
        var parent = f.parentID
        var visited: Set<UUID> = [f.id]
        while let p = parent, visited.insert(p).inserted, let pf = folder(id: p) {
            names.append(pf.name); parent = pf.parentID
        }
        return names.reversed().joined(separator: " › ")
    }

    @discardableResult
    func saveFolder(_ f: LibraryFolder) -> LibraryFolder {
        if let i = folderRecords.firstIndex(where: { $0.id == f.id }) { folderRecords[i] = f } else { folderRecords.append(f) }
        saveFolders()
        return f
    }

    /// Supprime le dossier ; son contenu remonte d'un niveau (rien n'est perdu).
    func deleteFolder(_ id: UUID) {
        guard let f = folder(id: id) else { return }
        for i in folderRecords.indices where folderRecords[i].parentID == id { folderRecords[i].parentID = f.parentID }
        for i in documents.indices where documents[i].folderID == id {
            documents[i].folderID = f.parentID
            persist(i)
        }
        folderRecords.removeAll { $0.id == id }
        saveFolders()
    }

    func moveDocument(_ docID: UUID, to folderID: UUID?) {
        guard let i = index(docID), !folderIsTrashed(folderID), !folderIsTrashed(documents[i].folderID) else { return }
        documents[i].folderID = folderID
        persist(i)
    }

    func moveFolder(_ id: UUID, to parent: UUID?) {
        guard id != parent, !folderIsTrashed(id), !folderIsTrashed(parent),
              let i = folderRecords.firstIndex(where: { $0.id == id }) else { return }
        // Un cycle issu d'anciennes métadonnées ne doit pas bloquer le thread principal.
        let parents = Dictionary(folderRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard FolderHierarchy.canMove(id, to: parent, parent: { parents[$0]?.parentID }) else { return }
        folderRecords[i].parentID = parent
        saveFolders()
    }

    // MARK: Pages

    private func writeFiles(docID: UUID, slideID: UUID, model: ReviewModel, notes: Bool = true) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder(docID), withIntermediateDirectories: true)
        if let cropped = model.cropped {
            try? cropped.jpegData(compressionQuality: 0.88)?.write(to: croppedURL(docID, slideID), options: .atomic)
        }
        if notes {
            if model.drawing.strokes.isEmpty {
                try? fm.removeItem(at: drawingURL(docID, slideID))
            } else {
                try? model.drawing.dataRepresentation().write(to: drawingURL(docID, slideID), options: .atomic)
            }
        }
        for block in model.blocks where block.kind == .image {
            let url = blockImageURL(docID, block.id)
            if !fm.fileExists(atPath: url.path), let img = model.blockImages[block.id] {
                try? img.jpegData(compressionQuality: 0.85)?.write(to: url, options: .atomic)
            }
        }
    }

    private func insertionIndex(_ i: Int, after: UUID?) -> Int {
        guard let after, let j = documents[i].slides.firstIndex(where: { $0.id == after }) else {
            return documents[i].slides.count
        }
        return j + 1
    }

    @discardableResult
    func addSlide(to docID: UUID, model: ReviewModel, after: UUID? = nil) -> UUID? {
        guard let i = index(docID) else { return nil }
        let slide = Slide(id: UUID(), hasPhoto: model.hasPhoto, quad: model.quad, detectedQuad: model.detectedQuad,
                          enhance: model.enhance, text: model.text, ocrText: model.ocrText, createdAt: .now,
                          version: 0, textBoxes: model.textBoxes, blocks: model.blocks)
        if let data = model.originalData {
            try? FileManager.default.createDirectory(at: folder(docID), withIntermediateDirectories: true)
            try? data.write(to: originalURL(docID, slide.id), options: .atomic)
        }
        writeFiles(docID: docID, slideID: slide.id, model: model)
        documents[i].slides.insert(slide, at: insertionIndex(i, after: after))
        persist(i)
        return slide.id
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

    @discardableResult
    func duplicatePage(_ slideID: UUID, in docID: UUID) -> UUID? {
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
            try copyFile(drawingURL(docID, original.id), drawingURL(docID, copy.id), required: !(inkHashes[original.id] ?? "").isEmpty)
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
                var n = ph; n.id = UUID()
                try copyFile(paths.photoCropped(docID, ph.id), paths.photoCropped(docID, n.id))
                try copyFile(paths.photoOriginal(docID, ph.id), paths.photoOriginal(docID, n.id))
                return n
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
            try copyFile(drawingURL(src, original.id), drawingURL(dst, copy.id), required: false)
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
                var n = ph; n.id = UUID()
                try copyFile(paths.photoCropped(src, ph.id), paths.photoCropped(dst, n.id), required: false)
                try copyFile(paths.photoOriginal(src, ph.id), paths.photoOriginal(dst, n.id), required: false)
                return n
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
    func writePageImage(_ image: UIImage, id: UUID, in docID: UUID) {
        try? FileManager.default.createDirectory(at: folder(docID), withIntermediateDirectories: true)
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
        try? data?.write(to: pageImageURL(docID, id), options: .atomic)
    }

    /// Enregistre l'encre, les zones de texte et les images libres de plusieurs pages en une fois.
    /// Renvoie les pages dont l'encre a été fusionnée avec celle d'un autre appareil (à recharger).
    @discardableResult
    func saveNotes(_ docID: UUID, _ notes: [UUID: PageNotes]) -> Set<UUID> {
        guard let i = index(docID), !newerFormat.contains(docID) else { return [] }
        let fm = FileManager.default
        let dir = folder(docID)
        var changed = false
        var merged = Set<UUID>()
        for j in documents[i].slides.indices {
            let id = documents[i].slides[j].id
            guard let n = notes[id] else { continue }
            let url = drawingURL(docID, id)
            let dirty = n.inkDirty || pendingInk[docID]?[id] != nil
            let oursHash = !dirty ? "" : (n.drawing.strokes.isEmpty ? "" : SyncIO.hash(n.drawing.dataRepresentation()))
            let baseHash = bases[docID]?.pages[id]?.inkHash ?? ""
            if dirty, oursHash != (inkHashes[id] ?? baseHash) || pendingInk[docID]?[id] != nil {
                var final = n.drawing
                // L'autre appareil a aussi écrit sur cette page ? On fusionne les traits.
                if let disk = SyncIO.read(StoredPage.self, at: SyncIO.pageURL(dir, id)),
                   disk.inkHash != baseHash, disk.rev != bases[docID]?.pages[id]?.rev {
                    if disk.inkHash.isEmpty {
                        final = Merge.ink(base: bases[docID]?.baseInk[id] ?? PKDrawing(), ours: n.drawing, theirs: PKDrawing())
                        merged.insert(id)
                    } else if let data = try? Data(contentsOf: url), let theirs = try? PKDrawing(data: data) {
                        final = Merge.ink(base: bases[docID]?.baseInk[id] ?? PKDrawing(), ours: n.drawing, theirs: theirs)
                        merged.insert(id)
                    } else {
                        pendingInk[docID, default: [:]][id] = n.drawing
                        failedDocuments.insert(docID)
                        reportError("L'encre de l'autre appareil n'est pas disponible. Ton tracé reste en mémoire.")
                        continue
                    }
                }
                do {
                    if final.strokes.isEmpty {
                        // Écrire un dessin vide de manière atomique : une panne ne doit pas effacer l'ancien fichier.
                        try SyncIO.writeData(final.dataRepresentation(), to: url)
                        inkHashes[id] = ""
                    } else {
                        let data = final.dataRepresentation()
                        try SyncIO.writeData(data, to: url)
                        inkHashes[id] = SyncIO.hash(data)
                    }
                    pendingInk[docID]?[id] = nil
                    if pendingInk[docID]?.isEmpty == true { pendingInk[docID] = nil }
                    bases[docID]?.baseInk[id] = final
                    changed = true
                } catch {
                    pendingInk[docID, default: [:]][id] = n.drawing
                    failedDocuments.insert(docID)
                    reportError("Enregistrement de l'encre impossible. Ton tracé reste en mémoire ; réessaie avant de fermer l'app.")
                }
            }
            if documents[i].slides[j].textBoxes != n.boxes {
                documents[i].slides[j].textBoxes = n.boxes
                changed = true
            }
            if documents[i].slides[j].photos != n.photos {
                // Un média peut être déplacé sur une autre page ou restauré par Annuler.
                documents[i].slides[j].photos = n.photos
                changed = true
            }
            if documents[i].slides[j].images != n.images {
                documents[i].slides[j].images = n.images
                changed = true
            }
        }
        if changed || failedDocuments.contains(docID) { persist(i) }
        return failedDocuments.contains(docID) ? [] : merged
    }

    func setPaper(_ paper: PaperStyle?, tone: PaperTone?, page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        if let paper { documents[i].slides[j].paper = paper.rawValue }
        if let tone { documents[i].slides[j].tone = tone.rawValue }
        persist(i)
    }

    func updateSlide(in docID: UUID, model: ReviewModel) {
        guard let i = index(docID), let sid = model.slideID,
              let j = documents[i].slides.firstIndex(where: { $0.id == sid }) else { return }
        // Conserver les médias retirés pour la récupération et les versions concurrentes.
        writeFiles(docID: docID, slideID: sid, model: model, notes: false)
        documents[i].slides[j].quad = model.quad
        documents[i].slides[j].enhance = model.enhance
        documents[i].slides[j].text = model.text
        documents[i].slides[j].ocrText = model.ocrText
        documents[i].slides[j].blocks = model.blocks
        documents[i].slides[j].version += 1
        persist(i)
    }

    func deleteSlide(_ slideID: UUID, in docID: UUID) {
        guard let i = index(docID), documents[i].slides.contains(where: { $0.id == slideID }) else { return }
        bases[docID]?.deleted.insert(slideID)
        documents[i].slides.removeAll { $0.id == slideID }
        persist(i)
    }

    // MARK: Réglages du carnet (onglets, volet des pages, accueil)

    /// Type de page par défaut du carnet : utilisé par toutes les nouvelles pages.
    func setDefaultPaperStyle(_ paper: PaperStyle, for docID: UUID) {
        guard let i = index(docID), documents[i].defaultPaper != paper.rawValue else { return }
        documents[i].defaultPaper = paper.rawValue
        persist(i)
    }

    /// Pivote des pages (portrait / paysage) ; l'orientation est retenue pour les nouvelles pages du carnet.
    func setLandscape(_ on: Bool, pages: [UUID], in docID: UUID) {
        guard let i = index(docID) else { return }
        for j in documents[i].slides.indices where pages.contains(documents[i].slides[j].id) && !documents[i].slides[j].isCover {
            documents[i].slides[j].landscape = on
        }
        documents[i].landscape = on
        persist(i)
    }

    /// Mode cours : modèle des nouvelles pages à cadres de ce carnet.
    func setNotebookTypography(font: String?, size: CGFloat?, for docID: UUID) {
        guard let i = index(docID), !newerFormat.contains(docID) else { return }
        var changed = false
        if let font, !font.isEmpty, documents[i].typingFont != font {
            documents[i].typingFont = font; changed = true
        }
        if let size, size.isFinite {
            let bounded = min(96, max(6, size))
            if documents[i].typingSize != bounded { documents[i].typingSize = bounded; changed = true }
        }
        if changed { persist(i) }
    }

    func setPressureCurve(_ curve: PressureCurve, for docID: UUID) {
        guard let i = index(docID), documents[i].pressureCurve != curve.values else { return }
        documents[i].pressureCurve = curve.values
        persist(i)
    }

    func setLectureNoteAppearance(_ appearance: LectureNoteAppearance, for docID: UUID) {
        guard let i = index(docID), !newerFormat.contains(docID),
              documents[i].lectureNoteAppearance != appearance else { return }
        documents[i].lectureNoteAppearance = appearance
        persist(i)
    }

    func setLectureNoteOverride(_ appearance: LectureNoteOverride?, region: Int, page: UUID, in docID: UUID) {
        guard let i = index(docID), !newerFormat.contains(docID),
              let j = documents[i].slides.firstIndex(where: { $0.id == page }),
              documents[i].slides[j].lecture?.noteRegions.indices.contains(region) == true else { return }
        var values = documents[i].slides[j].lectureNoteOverrides ?? [:]
        guard values[region] != appearance else { return }
        values[region] = appearance
        documents[i].slides[j].lectureNoteOverrides = values.isEmpty ? nil : values
        persist(i)
    }

    func setLectureTemplate(_ template: LectureTemplate?, for docID: UUID) {
        guard let i = index(docID), documents[i].lectureTemplate != template else { return }
        documents[i].lectureTemplate = template
        persist(i)
    }

    /// Arrêt du mode cours : seule la page affichée devient normale. Les autres pages et leurs objets restent intacts.
    @discardableResult
    func stopLecture(at page: UUID?, in docID: UUID) -> Bool {
        guard let i = index(docID), !newerFormat.contains(docID) else { return false }
        documents[i].lectureTemplate = nil
        if let page, let j = documents[i].slides.firstIndex(where: { $0.id == page && $0.lecture != nil }) {
            documents[i].slides[j].lecture = nil
            for k in documents[i].slides[j].photos.indices {
                documents[i].slides[j].photos[k].slot = nil
            }
        }
        persist(i)
        return true
    }

    /// Carnet créé « Cours avec diapos » : modèle du mode cours, et sa première page devient une page à cadres.
    func startLectureNotebook(_ docID: UUID, template: LectureTemplate, appearance: LectureNoteAppearance = LectureTemplate.legacyNoteAppearance) {
        guard let i = index(docID) else { return }
        documents[i].lectureTemplate = template
        documents[i].lectureNoteAppearance = appearance
        if let k = documents[i].slides.firstIndex(where: { !$0.isCover }) {
            documents[i].slides[k].lecture = template
            documents[i].slides[k].landscape = template.landscape ? true : nil
            if documents[i].slides[k].paper == PaperStyle.keyboard.rawValue { documents[i].slides[k].paper = PaperStyle.lined.rawValue }
        }
        persist(i)
    }

    /// Mode cours : nouvelle page à cadres (orientation du modèle, sans changer celle du carnet).
    func addLecturePage(to docID: UUID, after: UUID?, template: LectureTemplate, paper: PaperStyle) -> UUID? {
        guard let i = index(docID) else { return nil }
        var slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false, text: "",
                          ocrText: "", createdAt: .now, version: 0, paper: paper.rawValue)
        slide.landscape = template.landscape ? true : nil
        slide.lecture = template
        documents[i].slides.insert(slide, at: insertionIndex(i, after: after))
        persist(i)
        return slide.id
    }

    /// Mode cours : mise en page des fiches diapo (« stack » / « side »).
    func setLectureLayout(_ layout: String, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].lectureLayout = layout
        persist(i)
    }

    /// Texte lu affiché sous la photo, pour ce carnet.
    func setShowSlideText(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].showSlideText = on
        persist(i)
    }

    /// Garder le texte des schémas, pour ce carnet.
    func setSchemaText(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].schemaText = on
        persist(i)
    }

    /// Notes de l'IA dans le volet à côté de la page.
    func setAIInPanel(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].aiInPanel = on
        persist(i)
    }

    /// Volet IA d'une page : ajoute un message (question ou réponse), enregistré et synchronisé avec la page.
    func appendChat(_ message: AIChatMessage, page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].aiChat = (documents[i].slides[j].aiChat ?? []) + [message]
        persist(i)
    }

    func clearChat(page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].aiChat = nil
        persist(i)
    }

    /// Notes de l'IA automatiques après une photo, pour ce carnet seulement.
    func setAINotes(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].aiNotes = on
        persist(i)
    }

    func setKeyboardFingerLasso(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].keyboardFingerLasso = on
        persist(i)
    }

    func setHorizontal(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].horizontal = on
        persist(i)
    }

    func setFavorite(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].favorite = on
        persist(i)
    }

    func setFolderFavorite(_ on: Bool, for folderID: UUID) {
        guard let i = folderRecords.firstIndex(where: { $0.id == folderID }), !folderIsTrashed(folderID) else { return }
        folderRecords[i].favorite = on
        saveFolders()
    }

    var favoriteDocuments: [ScanDocument] { sortedDocuments.filter { $0.favorite == true } }
    var favoriteFolders: [LibraryFolder] { folders.filter { $0.favorite == true }.sorted { $0.name < $1.name } }

    func setCoverStyle(_ style: String, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].coverStyle = style
        persist(i)
    }

    /// Photo demandée à un autre appareil (nil : aucune ou traitée). Enregistrée tout de suite, pour qu'elle parte vite.
    func setCaptureRequest(_ request: CaptureRequest?, for docID: UUID) {
        guard let i = index(docID), documents[i].captureRequest != request else { return }
        documents[i].captureRequest = request
        persist(i)
    }

    /// Étiquette du titre de la couverture (nil : celle du style).
    func setCoverLabel(_ label: String?, for docID: UUID) {
        guard let i = index(docID), documents[i].coverLabel != label else { return }
        documents[i].coverLabel = label
        persist(i)
    }

    func setCoverFont(_ font: String?, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].coverFont = font
        persist(i)
    }

    func setTables(_ tables: [PageTable], page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }),
              (documents[i].slides[j].tables ?? []) != tables else { return }
        documents[i].slides[j].tables = tables.isEmpty ? nil : tables
        persist(i)
    }

    /// Vide une page (encre, textes, images, photos, tableaux, texte clavier) en gardant son papier.
    func clearPage(_ slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].textBoxes = []
        documents[i].slides[j].images = []
        documents[i].slides[j].photos = []
        documents[i].slides[j].blocks = []
        documents[i].slides[j].tables = nil
        documents[i].slides[j].richText = nil
        persist(i)
    }

    func setRichText(_ data: Data, page slideID: UUID, in docID: UUID) {
        setRichTexts([slideID: data], in: docID)
    }

    /// Enregistrer toutes les pages touchées par une redistribution dans le même document.
    func setRichTexts(_ changes: [UUID: Data], margins: [UUID: CGFloat?] = [:], in docID: UUID) {
        guard !changes.isEmpty || !margins.isEmpty, let i = index(docID) else { return }
        var changed = false
        for j in documents[i].slides.indices {
            let id = documents[i].slides[j].id
            if let data = changes[id], documents[i].slides[j].richText != data {
                documents[i].slides[j].richText = data
                changed = true
            }
            if let margin = margins[id], documents[i].slides[j].keyboardMargin != margin {
                documents[i].slides[j].keyboardMargin = margin
                changed = true
            }
        }
        if changed { persist(i) }
    }

    func deleteSlides(_ ids: [UUID], in docID: UUID) {
        guard let i = index(docID) else { return }
        for id in ids where documents[i].slides.contains(where: { $0.id == id }) { bases[docID]?.deleted.insert(id) }
        documents[i].slides.removeAll { ids.contains($0.id) }
        persist(i)
    }

    func moveSlides(fromOffsets source: IndexSet, toOffset destination: Int, in docID: UUID) {
        guard let i = index(docID) else { return }
        let slides = documents[i].slides
        guard !source.isEmpty, source.allSatisfy({ slides.indices.contains($0) }),
              (0...slides.count).contains(destination) else { return }
        let ordered = ReorderMath.moving(slides, sources: source, gap: destination)
        guard ordered.map(\.id) != slides.map(\.id) else { return }
        documents[i].slides = ordered
        persist(i)
    }

    /// Déplacement atomique d'un groupe, résolu par UUID sur la version actuelle.
    @discardableResult
    func moveSlides(_ ids: Set<UUID>, relativeTo target: UUID, after: Bool, in docID: UUID) -> Bool {
        guard let i = index(docID) else { return false }
        let slides = documents[i].slides
        let before = slides.map(\.id)
        let ordered = ReorderMath.movingIDs(before, selected: ids, target: target, after: after)
        guard ordered != before else { return false }
        let byID = Dictionary(uniqueKeysWithValues: slides.map { ($0.id, $0) })
        let result = ordered.compactMap { byID[$0] }
        guard result.count == slides.count else { return false }
        documents[i].slides = result
        persist(i)
        return true
    }

    func moveSlide(_ slideID: UUID, to targetID: UUID, in docID: UUID) {
        guard slideID != targetID, let i = index(docID),
              let from = documents[i].slides.firstIndex(where: { $0.id == slideID }),
              let to = documents[i].slides.firstIndex(where: { $0.id == targetID }) else { return }
        let slide = documents[i].slides.remove(at: from)
        documents[i].slides.insert(slide, at: to)
        persist(i)
    }

    // MARK: Flashcards

    func saveDeck(_ deck: FlashcardDeck, in docID: UUID) {
        guard let i = index(docID) else { return }
        if let j = documents[i].decks.firstIndex(where: { $0.id == deck.id }) { documents[i].decks[j] = deck }
        else { documents[i].decks.insert(deck, at: 0) }
        persist(i)
    }

    func deleteDeck(_ deckID: UUID, in docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].decks.removeAll { $0.id == deckID }
        persist(i)
    }

    // MARK: Export

    private func safeName(_ title: String) -> String {
        title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
    }

    /// Export intégral ou sélection explicite, sans suivi d'envoi.
    func export(_ docID: UUID, as format: ExportFormat, pages: [UUID]? = nil) async throws -> [URL] {
        guard var doc = document(docID) else { throw CocoaError(.fileNoSuchFile) }
        if let pages {
            let selected = Set(pages)
            doc.slides = doc.slides.filter { selected.contains($0.id) }
        }
        guard !doc.slides.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        return try await exportFiles(doc, as: format)
    }

    private func exportFiles(_ doc: ScanDocument, as format: ExportFormat) async throws -> [URL] {
        let fm = FileManager.default
        let dir = exportsURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = safeName(doc.title)

        switch format {
        case .native:
            let url = dir.appendingPathComponent("\(name).sidenotes")
            try await archiveData(of: doc).write(to: url, options: .atomic)
            return [url]

        case .pdf:
            let url = dir.appendingPathComponent("\(name).pdf")
            let pages = await renderPages(doc)
            try PageExporter.pdf(title: doc.title, pages: pages, to: url)
            return [url]

        case .goodnotes:
            guard !failedDocuments.contains(doc.id) else { throw CocoaError(.fileWriteUnknown) }
            let url = dir.appendingPathComponent("\(name).goodnotes")
            let pages = try await renderGoodnotesPages(doc)
            try await GoodnotesExporter.export(title: doc.title, pages: pages, to: url)
            return [url]

        case .png:
            let pages = await renderPages(doc)
            var urls: [URL] = []
            for (n, page) in pages.enumerated() {
                guard let png = PageExporter.image(page, title: doc.title, number: n + 1)?.pngData() else { throw CocoaError(.fileWriteUnknown) }
                let url = dir.appendingPathComponent(String(format: "%@ - page %02d.png", name, n + 1))
                try png.write(to: url, options: .atomic)
                urls.append(url)
            }
            return urls
        }
    }

    /// Unlike preview rendering, a native export must not silently skip missing
    /// media or unreadable drawings. All source files stay untouched.
    private func renderGoodnotesPages(_ doc: ScanDocument) async throws -> [ExportPage] {
        let p = paths
        return try await Task.detached(priority: .userInitiated) {
            try doc.slides.map { slide in
                let url = p.drawing(doc.id, slide.id)
                let drawing: PKDrawing
                do {
                    drawing = try PKDrawing(data: Data(contentsOf: url))
                } catch let error as NSError where error.domain == NSCocoaErrorDomain
                    && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                    drawing = PKDrawing() // A page never written on has no drawing file.
                }
                let content = p.content(slide, in: doc) { UIImage(contentsOfFile: $0.path) }
                guard (!slide.hasPhoto || content.cropped != nil),
                      (!slide.isPDF || content.pdfPage != nil),
                      slide.images.allSatisfy({ content.imageFiles[$0.id] != nil }),
                      slide.photos.allSatisfy({ content.photoFiles[$0.id] != nil }),
                      slide.blocks.filter({ $0.kind == .image }).allSatisfy({ content.blockImages[$0.id] != nil })
                else { throw GoodnotesArchive.Failure.invalidObject }
                return ExportPage(content: content, textBoxes: slide.textBoxes, drawing: drawing)
            }
        }.value
    }

    private func renderPages(_ doc: ScanDocument) async -> [ExportPage] {
        let p = paths
        return await Task.detached(priority: .userInitiated) {
            doc.slides.map { slide in
                let drawing = (try? Data(contentsOf: p.drawing(doc.id, slide.id))).flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
                let content = p.content(slide, in: doc) { UIImage(contentsOfFile: $0.path) }
                return ExportPage(content: content, textBoxes: slide.textBoxes, drawing: drawing)
            }
        }.value
    }

    // MARK: Import

    @discardableResult
    // MARK: Import PDF

    /// Découpe un PDF page par page : chaque page devient une page du carnet (fichier PDF d'une page, net à tous les zooms).
    /// Pages d'un PDF → pages du carnet. Tout le travail lourd se fait hors du fil principal (voir `PDFImporter`).
    private func pdfSlides(from url: URL, docID: UUID,
                           progress: @escaping @Sendable (PDFImporter.Step) -> Void) async throws -> [Slide] {
        let tmp = try PDFImporter.temporaryCopy(of: url)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let paths = self.paths
        try FileManager.default.createDirectory(at: paths.folder(docID), withIntermediateDirectories: true)
        let pages = try await PDFImporter.extract(tmp, destination: { paths.pdfPage(docID, $0) }, progress: progress)
        return pages.map { p in
            var slide = Slide(id: p.id, hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                              text: "", ocrText: p.text, createdAt: .now, version: 0,
                              paper: PaperStyle.blank.rawValue)
            slide.landscape = p.size.width > p.size.height ? true : nil
            slide.pdfAspect = p.size.height / p.size.width
            return slide
        }
    }

    /// Nouveau carnet à partir d'un PDF (couverture en option).
    func importPDF(from url: URL, title: String, cover: Bool, coverHex: String, folderID: UUID?,
                   progress: @escaping @Sendable (PDFImporter.Step) -> Void = { _ in }) async throws -> UUID {
        let id = UUID()
        let slides = try await pdfSlides(from: url, docID: id, progress: progress)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var doc = ScanDocument(id: id, title: t.isEmpty ? url.deletingPathExtension().lastPathComponent : t,
                               createdAt: .now, updatedAt: .now, slides: [], coverHex: coverHex, folderID: folderID,
                               defaultPaper: PaperStyle.defaultStyle.rawValue, defaultTone: PaperTone.defaultTone.rawValue)
        doc.pressureCurve = PressureCurve.storedDefault.values
        if cover {
            doc.slides.append(Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                                    text: "", ocrText: "", createdAt: .now, version: 0, isCover: true))
        }
        doc.slides += slides
        documents.append(doc)
        persist(documents.count - 1)
        return id
    }

    /// Ajoute les pages d'un PDF dans un carnet, à la suite de la page indiquée.
    @discardableResult
    func insertPDF(from url: URL, into docID: UUID, after: UUID?,
                   progress: @escaping @Sendable (PDFImporter.Step) -> Void = { _ in }) async throws -> [UUID] {
        guard index(docID) != nil else { return [] }
        let slides = try await pdfSlides(from: url, docID: docID, progress: progress)
        guard let i = index(docID) else { return [] }            // (le carnet a pu changer pendant l'import)
        let at = insertionIndex(i, after: after)
        documents[i].slides.insert(contentsOf: slides, at: at)
        persist(i)
        return slides.map(\.id)
    }

    func importNotebook(from url: URL) throws -> UUID {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let archive = try JSONDecoder().decode(NotebookArchive.self, from: data)
        guard archive.format == "sidenotes-notebook", [1, 2].contains(archive.version),
              Set(archive.document.slides.map(\.id)).count == archive.document.slides.count,
              archive.files.keys.allSatisfy({ !$0.isEmpty && !$0.contains("/") && !$0.contains("..") }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var doc = archive.document
        for slide in doc.slides {
            guard slide.pdfAspect.map({ $0.isFinite && $0 > 0 }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
            let required = paths.files(doc.id, slide).keys.filter { name in
                if name.hasSuffix("-drawing.pk") || name.hasSuffix("-original") { return false }
                if name == paths.cropped(doc.id, slide.id).lastPathComponent { return slide.hasPhoto }
                return true
            }
            guard required.allSatisfy({ archive.files[$0]?.isEmpty == false }) else { throw CocoaError(.fileReadCorruptFile) }
        }
        if index(doc.id) != nil || FileManager.default.fileExists(atPath: folder(doc.id).path) { doc.id = UUID() }   // déjà présent → on importe une copie
        doc.deletedAt = nil
        if let f = doc.folderID, folder(id: f) == nil { doc.folderID = nil }
        let dir = folder(doc.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, fileData) in archive.files where !name.contains("/") && !name.contains("..") {
            try fileData.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        documents.append(doc)
        persist(documents.count - 1)
        return doc.id
    }
}

enum PDFImportError: LocalizedError {
    case unreadable, locked
    var errorDescription: String? {
        switch self {
        case .unreadable: return "Ce PDF n'a pas pu être lu."
        case .locked: return "Ce PDF est protégé par un mot de passe : déverrouille-le d'abord (par exemple dans Fichiers)."
        }
    }
}

/// Pages PDF déjà ouvertes (évite de relire le fichier à chaque affichage).
enum PDFPageCache {
    private static let cache: NSCache<NSURL, CGPDFDocument> = {
        let cache = NSCache<NSURL, CGPDFDocument>()
        cache.countLimit = 12
        return cache
    }()
    static func page(_ url: URL) -> CGPDFPage? { document(url)?.page(at: 1) }
    static func document(_ url: URL) -> CGPDFDocument? {
        if let d = cache.object(forKey: url as NSURL) { return d }
        guard let d = CGPDFDocument(url as CFURL) else { return nil }
        cache.setObject(d, forKey: url as NSURL)
        return d
    }
}
