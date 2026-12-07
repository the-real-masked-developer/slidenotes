import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class LibraryStore {
    @ObservationIgnored private var documentStorage: [ScanDocument] = []
    @ObservationIgnored private let notebookObservation = LibraryNotebookObservation()

    /// Les écrans historiques observent toujours la collection. Les lectures
    /// ciblées ci-dessous utilisent le même stockage sans abonnement global.
    var documents: [ScanDocument] {
        get { access(keyPath: \.documents); return documentStorage }
        set {
            withMutation(keyPath: \.documents) {
                let previous = documentStorage
                let previousPositions = documentPositions
                if previous.count != newValue.count ||
                    !zip(previous, newValue).allSatisfy({ $0.0.id == $0.1.id }) {
                    documentPositions = nil
                }
                documentStorage = newValue
                // Le chemin historique peut aussi avoir changé les UUID de
                // pages à nombre constant. Revalider avant toute mutation ciblée.
                positionDocument = nil
                if catalogCache?.reconcileDocuments(newValue) == false { catalogCache = nil }
                notebookObservation.refresh({ self.unobservedDocument($0) }, previous: { id in
                    if let i = previousPositions?[id], previous.indices.contains(i), previous[i].id == id {
                        return previous[i]
                    }
                    return previous.first { $0.id == id }
                })
            }
        }
    }
    var folderRecords: [LibraryFolder] = [] {
        didSet {
            if let cache = folderIndexCache, !cache.matches(folderRecords) {
                folderIndexCache = nil
                catalogCache = nil
            }
        }
    }
    @ObservationIgnored private var catalogCache: LibraryCatalogIndex?
    @ObservationIgnored private var folderIndexCache: LibraryFolderIndex?
    var catalog: LibraryCatalogIndex {
        let docs = documents, records = folderRecords
        if let catalogCache { return catalogCache }
        let folderIndex = folderIndexCache ?? LibraryFolderIndex(records: records)
        folderIndexCache = folderIndex
        let value = LibraryCatalogIndex(documents: docs, records: records, folderIndex: folderIndex)
        catalogCache = value
        return value
    }
    /// Les autres écrans (favoris, déplacement, création) ne voient que les dossiers actifs.
    var folders: [LibraryFolder] { catalog.folders.map { folderRecords[$0] } }
    var persistenceError: String?
    @ObservationIgnored var failedDocuments: Set<UUID> = []
    /// Carnets écrits par une version plus récente de Sidenotes : lecture seule ici (rien n'est réécrit, rien n'est perdu).
    var newerFormat: Set<UUID> = []
    @ObservationIgnored var pendingInk: [UUID: [UUID: PKDrawing]] = [:]
    var inkReadIssues: [UUID: [UUID: InkReadIssue]] = [:]
    var journalBlocked: Set<UUID> = []
    func hasInkReadIssue(for docID: UUID) -> Bool {
        journalBlocked.contains(docID) || inkReadIssues[docID]?.isEmpty == false
    }
    @ObservationIgnored var foldersDirty = false
    @ObservationIgnored var activeInkWrite: ActiveInkWrite?
    var hasPendingWrites: Bool { activeInkWrite != nil || !failedDocuments.isEmpty || !pendingInk.isEmpty || foldersDirty }
    func hasPendingWrites(for docID: UUID) -> Bool {
        activeInkWrite?.docID == docID || failedDocuments.contains(docID) || pendingInk[docID]?.isEmpty == false
    }
    func reportError(_ message: String) { persistenceError = message }
    func dismissError() { persistenceError = nil }
    var openNotebookID: UUID?                    // carnet ouvert (pas de rechargement disque pendant l'édition)

    /// État « tel que lu / écrit » de chaque carnet : base des fusions avec l'autre appareil.
    struct DocBase {
        var meta: StoredNotebook
        var pages: [UUID: StoredPage]
        var deleted: Set<UUID> = []              // pages supprimées ici, pas encore propagées
        var baseInk: [UUID: PKDrawing] = [:]     // encre telle que lue (pour fusionner)
        var seen: [String: Date] = [:]           // dates de modification vues (détection des changements)
    }
    @ObservationIgnored var bases: [UUID: DocBase] = [:]
    @ObservationIgnored var inkHashes: [UUID: String] = [:]
    @ObservationIgnored private var positionDocument: UUID?
    @ObservationIgnored private var positions = PageIDIndex()
    @ObservationIgnored private var positionCount = -1
    @ObservationIgnored private var duplicatePageIDs = false

    /// Cache d'un seul carnet, vérifié contre l'identité réelle avant chaque usage.
    /// En cas de doublon historique ou d'index invalide, conserver le parcours complet.
    func scopedPagePositions(_ ids: Set<UUID>, in i: Int) -> [Int]? {
        let doc = documents[i]
        if positionDocument != doc.id || positionCount != doc.slides.count || ids.contains(where: { id in
            guard let j = positions[id], doc.slides.indices.contains(j) else { return true }
            return doc.slides[j].id != id
        }) {
            let ordered = doc.slides.map(\.id)
            positions = PageIDIndex(ordered)
            positionDocument = doc.id
            positionCount = ordered.count
            duplicatePageIDs = Set(ordered).count != ordered.count
        }
        guard !duplicatePageIDs else { return nil }
        let result = ids.compactMap { positions[$0] }
        guard result.count == ids.count else { return nil }
        return result.sorted()
    }
    let exportsURL = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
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
    var foldersURL: URL { root.appendingPathComponent("folders.json") }

    /// Carnets actifs (hors corbeille).
    var activeDocuments: [ScanDocument] { catalog.active.map { documents[$0] } }
    var sortedDocuments: [ScanDocument] { catalog.sorted.map { documents[$0] } }
    var trashedDocuments: [ScanDocument] { catalog.trash.map { documents[$0] } }
    // Les accès de l'éditeur n'ont pas besoin de reconstruire les tris.
    @ObservationIgnored private var documentPositions: [UUID: Int]?
    private func unobservedDocument(_ id: UUID) -> ScanDocument? {
        unobservedIndex(id).map { documentStorage[$0] }
    }

    func document(_ id: UUID) -> ScanDocument? {
        notebookObservation.document(id, current: unobservedDocument(id))
    }

    func editorDocument(_ id: UUID, owner: UUID) -> ScanDocument? {
        notebookObservation.document(id, current: unobservedDocument(id), owner: owner)
    }

    func editorMetadata(_ id: UUID, owner: UUID) -> NotebookEditorMetadata? {
        notebookObservation.metadata(id, current: unobservedDocument(id), owner: owner)
    }

    func beginEditorObservations(_ id: UUID, owner: UUID) { notebookObservation.begin(id, owner: owner) }
    func retainEditorObservations(_ pages: Set<UUID>, in id: UUID, owner: UUID) {
        notebookObservation.retainPages(pages, in: id, owner: owner)
    }
    func endEditorObservations(_ id: UUID, owner: UUID) { notebookObservation.end(id, owner: owner) }

    /// Chemin de persistance d'une page dont la position et l'identité ont
    /// déjà été validées. Aucun autre carnet ni page ne sont comparés.
    func setStoredSlide(_ slide: Slide, at j: Int, in i: Int) {
        let previous = documentStorage[i].slides[j]
        guard previous != slide else { return }
        // Un doublon historique est ambigu : utiliser la réconciliation
        // globale, et non attribuer une page à la mauvaise cellule.
        guard previous.id == slide.id,
              scopedPagePositions([slide.id], in: i)?.first == j else {
            documents[i].slides[j] = slide
            return
        }
        withMutation(keyPath: \.documents) {
            documentStorage[i].slides[j] = slide
            notebookObservation.updatePage(slide, in: documentStorage[i], position: j)
        }
    }

    /// Mutations de métadonnées autorisées : aucune modification des pages
    /// ni des identités. L'ordre des carnets stockés ne change pas.
    private func setCatalogMetadata<Value: Equatable>(_ keyPath: WritableKeyPath<ScanDocument, Value>, _ value: Value, at i: Int) {
        guard documentStorage[i][keyPath: keyPath] != value else { return }
        withMutation(keyPath: \.documents) {
            documentStorage[i][keyPath: keyPath] = value
            if catalogCache?.updateDocument(at: i, documents: documentStorage) == false { catalogCache = nil }
            notebookObservation.updateMetadata(documentStorage[i])
        }
    }
    func setUpdatedAt(_ date: Date, at i: Int) { setCatalogMetadata(\.updatedAt, date, at: i) }
    func setDocumentDeletedAt(_ date: Date?, at i: Int) { setCatalogMetadata(\.deletedAt, date, at: i) }
    func setDocumentFolder(_ folder: UUID?, at i: Int) { setCatalogMetadata(\.folderID, folder, at: i) }

    func pagePresentation(_ id: UUID, cover: Bool, owner: UUID? = nil) -> ScanDocument? {
        notebookObservation.presentation(id, current: unobservedDocument(id), cover: cover, owner: owner)
    }

    func slide(_ page: UUID, in id: UUID, hint: Int?, owner: UUID? = nil) -> Slide? {
        notebookObservation.slide(page, in: id, current: unobservedDocument(id), hint: hint, owner: owner)
    }

    func index(_ id: UUID) -> Int? {
        access(keyPath: \.documents)
        return unobservedIndex(id)
    }

    private func unobservedIndex(_ id: UUID) -> Int? {
        if let documentPositions { return documentPositions[id] }
        let positions = Dictionary(documentStorage.enumerated().map { ($0.element.id, $0.offset) },
                                   uniquingKeysWith: { first, _ in first })
        documentPositions = positions
        return positions[id]
    }

}
