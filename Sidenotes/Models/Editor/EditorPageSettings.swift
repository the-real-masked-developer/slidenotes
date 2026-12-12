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
    var defaultPaper: PaperStyle { notebookMetadata?.defaultPaper.flatMap(PaperStyle.init(rawValue:)) ?? .defaultStyle }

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
        get { notebookMetadata?.showSlideText ?? SettingsKeys.showSlideTextByDefault }
        set { store.setShowSlideText(newValue, for: docID) }
    }

    /// Texte des schémas gardé dans le texte affiché : choix du carnet, sinon le réglage général (non par défaut).
    var keepSchemaText: Bool {
        get { CaptureDisplayDefaults.resolvedSchemaText(notebook: notebookMetadata?.schemaText, device: SettingsKeys.schemaTextByDefault) }
        set { store.setSchemaText(newValue, for: docID) }
    }

    /// Notes de l'IA automatiques après chaque photo : choix du carnet, sinon le réglage général.
    var autoAINotes: Bool {
        get { notebookMetadata?.aiNotes ?? SideNotes.autoEnabled }
        set { store.setAINotes(newValue, for: docID); toast = newValue ? "Notes de l'IA activées pour ce carnet" : "Notes de l'IA coupées pour ce carnet" }
    }

    var horizontalScroll: Bool {
        get { notebookMetadata?.horizontal ?? false }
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
        flushPendingRichEdit?()
        saveNow()
        guard !inkReadBlocked, !store.hasPendingWrites(for: docID) else { return }
        let before = document
        guard store.moveSlides(ids, relativeTo: target, after: after, in: docID) else { return }
        if let before, let after = document, selection == nil, !store.hasPendingWrites(for: docID),
           before.differsOnlyByPageOrder(from: after) {
            // Le déplacement pur n'invalide ni l'encre ni les miniatures
            // par UUID. Un conflit distant conserve le chemin complet.
            layout.replaceOrder(after.slides.map(\.id))
            rebuildPageGeometry()
            layout.markChanged()
            resetHistory()
        } else {
            reload()
        }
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
        // Le stockage fixe le papier des autres pages et le nouveau défaut
        // dans une seule mutation, puis écrit uniquement les changements.
        store.setPaper(paper, tone: tone, page: id, in: docID, rememberForNewPages: true)
        reload()
        if currentPageID == id {
            if paper == .keyboard { startTyping(on: id) }
            else { updatePageTool() }
        }
    }

    /// Après une modification externe (scan, texte de la diapo, IA…).
    func externalChange() {
        saveNow()
        reload()
    }

    // MARK: Miniatures (avec l'encre)

    func thumbnailKey(for id: UUID) -> String {
        let s = slide(id)
        return mediaCache.thumbnailKey(page: id, contentVersion: s?.version ?? 0,
                                       textVersion: richState.pageVersion(id), landscape: s?.isLandscape ?? false, paper: s?.paper ?? "")
    }

    /// Le cache de page est utilisé uniquement s'il correspond au dessin
    /// canonique exact. Les autres plans, y compris les surlignages,
    /// conservent le rendu de référence et le même ordre de composition.
    func thumbnailOptimized(for id: UUID) async -> UIImage? {
        let key = thumbnailKey(for: id)
        if let cached = mediaCache.preview(page: id,key: key) { return cached }
        #if !targetEnvironment(simulator)
        if #available(iOS 26.0, macCatalyst 26.0, *),
           UserDefaults.standard.bool(forKey: "render.metal4.experimental"),
           selection(on: id) == nil,
           let source = mediaCache.metalSource(for: id), source.markerVisible,
           source.metalInkExact, source.erasure == nil,
           let cache = source.thumbnailInkCache as? MetalInkPageCache,
           let drawing = self.drawing(on: id),
           let snapshot = cache.thumbnailSnapshot(matching: PKDrawing(strokes: drawing.strokes.filter { !InkOrder.isHighlight($0) }),
                                                  revision: source.writingRevision),
           let reducer = MetalInkThumbnailReducer.shared {
            let revision = source.writingRevision
            let reduced = await reducer.render(snapshot) {
                !Task.isCancelled && self.thumbnailKey(for: id) == key &&
                source.markerVisible && source.writingRevision == revision &&
                source.metalInkExact && source.erasure == nil && self.selection(on: id) == nil
            }
            guard !Task.isCancelled, thumbnailKey(for: id) == key else { return nil }
            if let reduced {
                return mediaCache.preview(page: id,key: key) {
                    let page = ExportPage(content: content(for: id),textBoxes: boxesOnPage(id) ?? [],drawing: drawing)
                    let renderer = ImageRenderer(content: PageRenderView(page:page,thumbnailInk:reduced))
                    renderer.proposedSize = ProposedViewSize(width:page.content.width,height:nil)
                    renderer.scale = 0.45
                    return renderer.uiImage
                }
            }
        }
        #endif
        guard !Task.isCancelled, thumbnailKey(for: id) == key else { return nil }
        return thumbnail(for:id)
    }

    func thumbnail(for id: UUID) -> UIImage? {
        let key = thumbnailKey(for: id)
        return mediaCache.preview(page: id, key: key) {
            var drawing = self.drawing(on: id) ?? PKDrawing()
            if let sel = selection(on: id) { drawing.strokes.append(contentsOf: sel.strokes) }
            let selectedBoxes = selection(on: id)?.boxes ?? []
            let page = ExportPage(content: content(for: id), textBoxes: (boxesOnPage(id) ?? []) + selectedBoxes,
                                  drawing: drawing)
            let renderer = ImageRenderer(content: PageRenderView(page: page))
            renderer.proposedSize = ProposedViewSize(width: page.content.width, height: nil)
            renderer.scale = 0.45
            return renderer.uiImage
        }
    }

}
