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
}

@MainActor
final class LibraryNotebookObservation {
    private final class Notebook {
        var document: LibraryObservedValue<ScanDocument?>?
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

    func document(_ id: UUID, current: ScanDocument?) -> ScanDocument? {
        let n = notebook(id)
        if let cell = n.document { return cell.value }
        let cell = LibraryObservedValue(current)
        n.document = cell
        return cell.value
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

    func presentation(_ id: UUID, current: ScanDocument?, cover: Bool) -> ScanDocument? {
        let n = notebook(id)
        if let cell = cover ? n.cover : n.paper { return cell.value }
        let cell = LibraryObservedValue(Self.presentation(current, cover: cover))
        if cover { n.cover = cell } else { n.paper = cell }
        return cell.value
    }

    func slide(_ page: UUID, in id: UUID, current: ScanDocument?, hint: Int?) -> Slide? {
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

    func replace(_ next: Set<UUID>) {
        let changed = members.symmetricDifference(next)
        members = next
        for id in changed { cells[id]?.update(next.contains(id)) }
    }
}
