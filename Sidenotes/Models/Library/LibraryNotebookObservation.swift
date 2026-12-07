import Foundation
import Observation

/// Les cellules dérivées partagent les valeurs COW de la bibliothèque, jamais
/// une seconde source modifiable. Une lecture locale ne touche pas documents.
@MainActor @Observable
final class LibraryObservedValue<Value: Equatable> {
    private(set) var value: Value
    init(_ value: Value) { self.value = value }
    func update(_ next: Value) {
        if value != next { value = next }
    }
    func assignChanged(_ next: Value) { value = next }
}

/// Métadonnées de commande distinctes du tableau des pages et de la date
/// d'autosave. Ce type dérivé ne participe à aucune sérialisation.
struct NotebookEditorMetadata: Equatable {
    let title: String
    let typingFont: String?
    let typingSize: CGFloat?
    let keyboardFingerLasso: Bool?
    let pressureCurve: [Double]?
    let defaultPaper: String?
    let horizontal: Bool?
    let showSlideText: Bool?
    let schemaText: Bool?
    let aiNotes: Bool?

    init(_ doc: ScanDocument) {
        title = doc.title; typingFont = doc.typingFont; typingSize = doc.typingSize
        keyboardFingerLasso = doc.keyboardFingerLasso; pressureCurve = doc.pressureCurve
        defaultPaper = doc.defaultPaper; horizontal = doc.horizontal
        showSlideText = doc.showSlideText; schemaText = doc.schemaText; aiNotes = doc.aiNotes
    }
}

@MainActor
final class LibraryNotebookObservation {
    private final class Notebook {
        var document: LibraryObservedValue<ScanDocument?>?
        var editorDocument: LibraryObservedValue<ScanDocument?>?
        var metadata: LibraryObservedValue<NotebookEditorMetadata?>?
        var owner: UUID?
        var paper: LibraryObservedValue<ScanDocument?>?
        var cover: LibraryObservedValue<ScanDocument?>?
        var pages: [UUID: LibraryObservedValue<Slide?>] = [:]
        var positions: [UUID: Int] = [:]
    }

    private var notebooks: [UUID: Notebook] = [:]

    private func notebook(_ id: UUID) -> Notebook {
        if let n = notebooks[id] { return n }
        let n = Notebook()
        notebooks[id] = n
        return n
    }

    func document(_ id: UUID, current: ScanDocument?, owner: UUID? = nil) -> ScanDocument? {
        if let owner, notebooks[id]?.owner != owner { return current }
        let n = notebook(id)
        if let cell = owner == nil ? n.document : n.editorDocument { return cell.value }
        let cell = LibraryObservedValue(current)
        if owner == nil { n.document = cell } else { n.editorDocument = cell }
        return cell.value
    }

    func metadata(_ id: UUID, current: ScanDocument?, owner: UUID? = nil) -> NotebookEditorMetadata? {
        if let owner, notebooks[id]?.owner != owner { return current.map(NotebookEditorMetadata.init) }
        let n = notebook(id)
        if let cell = n.metadata { return cell.value }
        let cell = LibraryObservedValue(current.map(NotebookEditorMetadata.init))
        n.metadata = cell
        return cell.value
    }

    func begin(_ id: UUID, owner: UUID) {
        let n = notebook(id)
        if let previous = n.owner, previous != owner { end(id, owner: previous) }
        notebook(id).owner = owner
    }

    func retainPages(_ pages: Set<UUID>, in id: UUID, owner: UUID) {
        guard let n = notebooks[id], n.owner == owner else { return }
        for page in Array(n.pages.keys) where !pages.contains(page) {
            n.pages[page]?.update(nil)
            n.pages[page] = nil
            n.positions[page] = nil
        }
    }

    func end(_ id: UUID, owner: UUID) {
        guard let n = notebooks[id], n.owner == owner else { return }
        n.owner = nil
        n.pages.removeAll(); n.positions.removeAll()
        n.paper = nil; n.cover = nil
        n.editorDocument = nil; n.metadata = nil
        // Les lecteurs historiques du carnet peuvent encore être affichés
        // dans la bibliothèque. Ils conservent leur observation.
        if n.document == nil { notebooks[id] = nil }
    }

    func observedPageCount(in id: UUID) -> Int { notebooks[id]?.pages.count ?? 0 }

    func updateMetadata(_ doc: ScanDocument) {
        guard let n = notebooks[doc.id] else { return }
        n.document?.assignChanged(doc)
        n.editorDocument?.assignChanged(doc)
        n.metadata?.update(NotebookEditorMetadata(doc))
        n.paper?.update(Self.presentation(doc, cover: false))
        n.cover?.update(Self.presentation(doc, cover: true))
    }

    func updatePage(_ page: Slide, in doc: ScanDocument, position: Int) {
        guard let n = notebooks[doc.id] else { return }
        n.document?.assignChanged(doc)
        n.editorDocument?.assignChanged(doc)
        if let cell = n.pages[page.id] {
            // Les commandes directes garantissent une identité unique ou
            // prennent le chemin de repli global avant d'arriver ici.
            n.positions[page.id] = position
            cell.update(page)
        }
    }

    /// Seuls les champs effectivement lus par LibraryPaths.content/PaperSpec.
    /// La couverture observe en plus ses métadonnées graphiques.
    static func presentation(_ doc: ScanDocument?, cover: Bool) -> ScanDocument? {
        guard let doc else { return nil }
        var result = ScanDocument(id: doc.id, title: cover ? doc.title : "",
                                  createdAt: cover ? doc.createdAt : .distantPast,
                                  updatedAt: .distantPast, slides: [])
        result.defaultPaper = doc.defaultPaper
        result.defaultTone = doc.defaultTone
        result.lectureNoteAppearance = doc.lectureNoteAppearance
        if cover {
            result.coverHex = doc.coverHex
            result.coverFont = doc.coverFont
            result.coverStyle = doc.coverStyle
            result.coverLabel = doc.coverLabel
        }
        return result
    }

    func presentation(_ id: UUID, current: ScanDocument?, cover: Bool, owner: UUID? = nil) -> ScanDocument? {
        if let owner, notebooks[id]?.owner != owner { return Self.presentation(current, cover: cover) }
        let n = notebook(id)
        if let cell = cover ? n.cover : n.paper { return cell.value }
        let cell = LibraryObservedValue(Self.presentation(current, cover: cover))
        if cover { n.cover = cell } else { n.paper = cell }
        return cell.value
    }

    func slide(_ page: UUID, in id: UUID, current: ScanDocument?, hint: Int?, owner: UUID? = nil) -> Slide? {
        if let owner, notebooks[id]?.owner != owner {
            let slides = current?.slides ?? []
            if let hint, slides.indices.contains(hint), slides[hint].id == page { return slides[hint] }
            return slides.first { $0.id == page }
        }
        let n = notebook(id)
        if let cell = n.pages[page] { return cell.value }
        let slides = current?.slides ?? []
        let position = hint.flatMap { slides.indices.contains($0) && slides[$0].id == page ? $0 : nil }
            ?? slides.firstIndex { $0.id == page }
        let cell = LibraryObservedValue(position.map { slides[$0] })
        n.positions[page] = position
        n.pages[page] = cell
        return cell.value
    }

    /// Comparer les seules cellules déjà consultées. Le chemin ordinaire
    /// utilise leur indice connu ; une réorganisation reconstruit au plus
    /// une table d'indices pour le carnet concerné.
    func refresh(_ lookup: (UUID) -> ScanDocument?, previous: ((UUID) -> ScanDocument?)? = nil) {
        for (id, n) in notebooks {
            let doc = lookup(id)
            n.document?.update(doc)
            n.editorDocument?.update(doc)
            n.metadata?.update(doc.map(NotebookEditorMetadata.init))
            if let cell = n.paper { cell.update(Self.presentation(doc, cover: false)) }
            if let cell = n.cover { cell.update(Self.presentation(doc, cover: true)) }
            guard !n.pages.isEmpty else { continue }
            // Une sauvegarde de métadonnées (date, titre, etc.) ou un autre
            // carnet ne doit pas parcourir toutes les pages déjà consultées.
            if let previous, previous(id)?.slides == doc?.slides { continue }
            let slides = doc?.slides ?? []
            var fallback: [UUID: Int]?
            for (page, cell) in n.pages {
                let position: Int?
                if let i = n.positions[page], slides.indices.contains(i), slides[i].id == page {
                    position = i
                } else {
                    if fallback == nil {
                        fallback = Dictionary(slides.enumerated().map { ($0.element.id, $0.offset) },
                                              uniquingKeysWith: { first, _ in first })
                    }
                    position = fallback?[page]
                }
                n.positions[page] = position
                cell.update(position.map { slides[$0] })
            }
        }
    }
}

/// Les changements OCR/IA sont identifiés par photo, pas par carnet.
@MainActor
final class LibraryObservedMembership {
    private var members: Set<UUID> = []
    private var cells: [UUID: LibraryObservedValue<Bool>] = [:]

    func contains(_ id: UUID) -> Bool {
        if let cell = cells[id] { return cell.value }
        let cell = LibraryObservedValue(members.contains(id))
        cells[id] = cell
        return cell.value
    }

    func retainObservers(_ ids: Set<UUID>) {
        cells = cells.filter { ids.contains($0.key) }
    }

    func replace(_ next: Set<UUID>) {
        let changed = members.symmetricDifference(next)
        members = next
        for id in changed { cells[id]?.update(next.contains(id)) }
    }
}
