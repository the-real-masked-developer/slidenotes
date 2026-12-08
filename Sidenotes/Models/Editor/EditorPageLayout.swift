import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Mise en page & synchronisation

    /// Recharge les pages depuis le stockage (après ajout, suppression, réorganisation, édition du texte…).
    /// L'encre en cours est d'abord redécoupée par page pour suivre ses pages.
    func reload(keepInk: Bool = true, resetUndo: Bool = true) {
        if !keepInk {
            richState.discardCleanCache()   // version de l'autre appareil
            persistence.invalidateBaseline()                              // tout revérifier au prochain enregistrement
        }
        let slides = document?.slides ?? []
        let oldIDs = Set(pageIDs)
        layout.replaceOrder(slides.map(\.id))
        let activeIDs = Set(pageIDs)
        if oldIDs != activeIDs { persistence.invalidateBaseline() }
        mediaCache.retainPages(activeIDs)
        richState.retainPages(activeIDs)
        finalizeSelection(commitHistory: false)
        for s in slides where !oldIDs.contains(s.id) || !keepInk {
            setBoxes(s.textBoxes, on: s.id)
            setImages(s.images, on: s.id)
            setPhotos(s.photos, on: s.id)
        }
        textBoxes = textBoxes.filter { activeIDs.contains($0.key) }
        pageImages = pageImages.filter { activeIDs.contains($0.key) }
        pagePhotos = pagePhotos.filter { activeIDs.contains($0.key) }
        retainPageObjectObservers(activeIDs)
        store.retainEditorObservations(activeIDs, in: docID, owner: observationOwner)

        rebuildPageGeometry()

        inkState.reload(pages: pageIDs, retaining: keepInk ? oldIDs : [], load: { store.loadInk(docID, $0) })
        invalidateThumbnails()
        layout.markChanged()
        if resetUndo { resetHistory() }
        layout.clampCurrentPage()
        updatePageTool()
    }

    @discardableResult
    func rebuildPageGeometry() -> Bool {
        layout.rebuild(horizontal: document?.horizontal ?? false,
                       width: { slide($0)?.pageWidth ?? PageMetrics.width }, height: { measure($0) })
    }

    /// Taille affichée d'une page (largeur, hauteur).
    func displaySize(of id: UUID) -> CGSize {
        let w = slide(id)?.pageWidth ?? PageMetrics.width
        return CGSize(width: w, height: layout.displayHeight(for: id, fallback: slide(id)?.pageMinHeight ?? PageMetrics.minHeight))
    }

    func setObjectDrag(_ on: Bool) {
        selectionState.setDragging(on)
    }

    func pageFrame(_ i: Int) -> CGRect? { layout.geometry.frame(i) }

    func pageIndex(at pt: CGPoint) -> Int { layout.geometry.page(at: pt) }

    func visiblePageIndices(in rect: CGRect) -> [Int] {
        let pinned = tool == .text ? [activeRichPage, richFocus?.page].compactMap { $0 } : []
        return layout.visibleIndices(in: rect, pinned: pinned)
    }

    func updateCurrentPage(center: CGPoint) {
        let previous = currentPageID
        layout.updateCurrentPage(center: center)
        if previous != currentPageID { updatePageTool() }
    }

    func scrollTo(_ index: Int) {
        guard pageIDs.indices.contains(index) else { return }
        layout.scroll(to: index)
        updatePageTool()
    }

    /// Encre de chaque page, sélection en cours comprise (coordonnées de page).
    func splitDrawing() -> [UUID: PKDrawing] {
        inkState.snapshot(including: selection?.strokes ?? [], page: selection?.pageID)
    }

}
