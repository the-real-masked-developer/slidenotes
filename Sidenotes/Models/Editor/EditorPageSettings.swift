import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Pages

    func addBlankPage(_ paper: PaperStyle, tone: PaperTone? = nil) {
        saveNow()
        store.setDefaultPaperStyle(paper, for: docID)        // les pages suivantes seront du même type
        guard let id = store.addBlankPage(to: docID, after: currentPageID, paper: paper, tone: tone) else { return }
        reload()
        if let i = indexOfPage(id) { scrollTo(i) }
        if paper == .keyboard { startTyping(on: id) }
    }

    /// Type de page par défaut du carnet (ligné si rien n'a été choisi).
    var defaultPaper: PaperStyle { document?.defaultPaper.flatMap(PaperStyle.init(rawValue:)) ?? .defaultStyle }

    /// Nouvelle page à la fin du carnet, comme la dernière page (tirer au-delà de la dernière page).
    func addPageAtEnd() {
        saveNow()
        guard let id = store.addPage(to: docID, like: pageIDs.last, after: pageIDs.last) else { return }
        didAddPage(id)
        toast = "Nouvelle page ajoutée"
    }

    /// Pages d'un PDF ajoutées à la suite de la page affichée.
    /// Import d'un PDF dans ce carnet, en arrière-plan (l'écriture reste possible pendant ce temps).
    func insertPDF(from url: URL) {
        saveNow()
        let after = currentPageID
        toast = "Import du PDF…"
        Task {
            do {
                let ids = try await store.insertPDF(from: url, into: docID, after: after) { [weak self] s in
                    Task { @MainActor in self?.toast = PDFImportStepText.of(s) }
                }
                saveNow()
                reload()
                if let first = ids.first, let i = indexOfPage(first) { scrollTo(i) }
                toast = "\(ids.count) page\(ids.count > 1 ? "s" : "") du PDF ajoutée\(ids.count > 1 ? "s" : "")"
            } catch {
                toast = error.localizedDescription
            }
        }
    }

    func setLandscape(_ on: Bool, pages: [UUID]) {
        saveNow()
        store.setLandscape(on, pages: pages, in: docID)
        reload()
    }

    /// Deux tapes à deux doigts = annuler, à trois doigts = rétablir (activé par défaut).
    static var tapUndoEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "gesture.tapUndo") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "gesture.tapUndo") }
    }
    /// Texte lu affiché sous la photo : choix du carnet, sinon le réglage général (non par défaut).
    var showSlideText: Bool {
        get { document?.showSlideText ?? SettingsKeys.showSlideTextByDefault }
        set { store.setShowSlideText(newValue, for: docID) }
    }

    /// Texte des schémas gardé dans le texte affiché : choix du carnet, sinon le réglage général (non par défaut).
    var keepSchemaText: Bool {
        get { CaptureDisplayDefaults.resolvedSchemaText(notebook: document?.schemaText, device: SettingsKeys.schemaTextByDefault) }
        set { store.setSchemaText(newValue, for: docID) }
    }

    /// Notes de l'IA automatiques après chaque photo : choix du carnet, sinon le réglage général.
    var autoAINotes: Bool {
        get { document?.aiNotes ?? SideNotes.autoEnabled }
        set { store.setAINotes(newValue, for: docID); toast = newValue ? "Notes de l'IA activées pour ce carnet" : "Notes de l'IA coupées pour ce carnet" }
    }

    var horizontalScroll: Bool {
        get { document?.horizontal ?? false }
        set {
            saveNow()
            let page = currentPage
            store.setHorizontal(newValue, for: docID)
            reload()
            scrollTo(page)
        }
    }

    func deletePages(_ ids: [UUID]) {
        saveNow()
        store.deleteSlides(ids, in: docID)
        reload()
    }

    func movePages(fromOffsets source: IndexSet, toOffset destination: Int) {
        let before = pageIDs
        guard !source.isEmpty, source.allSatisfy({ before.indices.contains($0) }),
              (0...before.count).contains(destination), !before.isEmpty else { return }
        let target = before[min(destination, before.count - 1)]
        movePages(Set(source.map { before[$0] }), relativeTo: target, after: destination == before.count)
    }

    /// Résoudre les identifiants après saveNow : une fusion iCloud peut avoir déplacé des indices.
    func movePages(_ ids: Set<UUID>, relativeTo target: UUID, after: Bool) {
        let active = currentPageID
        saveNow()
        guard store.moveSlides(ids, relativeTo: target, after: after, in: docID) else { return }
        reload()
        if let active, let index = indexOfPage(active) { scrollTo(index) }
    }

    func duplicatePage(_ id: UUID) {
        saveNow()
        guard let copy = store.duplicatePage(id, in: docID) else { return }
        reload()
        if let i = indexOfPage(copy) { scrollTo(i) }
    }

    func deletePage(_ id: UUID) {
        saveNow()
        store.deleteSlide(id, in: docID)
        reload()
    }

    func movePage(_ id: UUID, to target: UUID) {
        saveNow()
        store.moveSlide(id, to: target, in: docID)
        reload()
    }

    func setPaper(_ paper: PaperStyle?, tone: PaperTone? = nil, for id: UUID) {
        saveNow()
        if let paper { store.setDefaultPaperStyle(paper, for: docID) }   // toutes les nouvelles pages suivent
        store.setPaper(paper, tone: tone, page: id, in: docID)
        reload()
        if paper == .keyboard { startTyping(on: id) }
    }

    /// Après une modification externe (scan, texte de la diapo, IA…).
    func externalChange() {
        saveNow()
        reload()
    }

    // MARK: Miniatures (avec l'encre)

    func thumbnailKey(for id: UUID) -> String {
        let s = slide(id)
        return "\(id)-\(s?.version ?? 0)-\(thumbnailRevisions.key(for: id))-\(richVersion)-\(s?.isLandscape ?? false)-\(s?.paper ?? "")"
    }

    func thumbnail(for id: UUID) -> UIImage? {
        let key = thumbnailKey(for: id)
        if let t = thumbnails[id], t.key == key { return t.image }
        var drawing = inks[id] ?? PKDrawing()
        if let sel = selection, sel.pageID == id { drawing.strokes.append(contentsOf: sel.strokes) }
        let page = ExportPage(content: content(for: id), textBoxes: (textBoxes[id] ?? []) + (selection?.pageID == id ? selection!.boxes : []),
                              drawing: drawing)
        let renderer = ImageRenderer(content: PageRenderView(page: page))
        renderer.proposedSize = ProposedViewSize(width: page.content.width, height: nil)
        renderer.scale = 0.45
        let img = renderer.uiImage
        if let img {
            // Cache borné, sans parcours de toutes les clés à chaque rendu.
            if thumbnails[id] == nil, thumbnails.count >= 48, let victim = thumbnails.keys.first {
                thumbnails.removeValue(forKey: victim)
            }
            thumbnails[id] = (key, img)
        } else { thumbnails[id] = nil }
        releaseImages(for: id)
        return img
    }

}
