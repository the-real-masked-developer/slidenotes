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
            richCache = richCache.filter { richDirty.contains($0.key) }   // version de l'autre appareil
            savedInkPrint = [:]                                             // tout revérifier au prochain enregistrement
        }
        let slides = document?.slides ?? []
        let oldIDs = Set(pageIDs)
        layout.replaceOrder(slides.map(\.id))
        let activeIDs = Set(pageIDs)

        finalizeSelection(commitHistory: false)
        for s in slides where !oldIDs.contains(s.id) || !keepInk {
            textBoxes[s.id] = s.textBoxes
            pageImages[s.id] = s.images
            pagePhotos[s.id] = s.photos
        }
        textBoxes = textBoxes.filter { activeIDs.contains($0.key) }
        pageImages = pageImages.filter { activeIDs.contains($0.key) }
        pagePhotos = pagePhotos.filter { activeIDs.contains($0.key) }

        rebuildPageGeometry()

        var fresh: [UUID: PKDrawing] = [:]
        for id in pageIDs {
            fresh[id] = (keepInk && oldIDs.contains(id)) ? (inks[id] ?? PKDrawing()) : store.loadInk(docID, id)
        }
        inks = fresh
        drawingRevision += 1
        invalidateThumbnails()
        layout.markChanged()
        if resetUndo { resetHistory() }
        layout.clampCurrentPage()
    }

    @discardableResult
    func rebuildPageGeometry() -> Bool {
        let heights = pageIDs.map(measure)
        let widths = pageIDs.map { slide($0)?.pageWidth ?? PageMetrics.width }
        return layout.rebuild(widths: widths, heights: heights, horizontal: document?.horizontal ?? false)
    }

    /// Taille affichée d'une page (largeur, hauteur).
    func displaySize(of id: UUID) -> CGSize {
        let w = slide(id)?.pageWidth ?? PageMetrics.width
        if let i = indexOfPage(id), heights.indices.contains(i) { return CGSize(width: w, height: heights[i]) }
        return CGSize(width: w, height: slide(id)?.pageMinHeight ?? PageMetrics.minHeight)
    }

    func setObjectDrag(_ on: Bool) {
        guard objectDragging != on else { return }
        objectDragging = on
        onObjectDrag?(on)
    }

    func pageFrame(_ i: Int) -> CGRect? { layout.geometry.frame(i) }

    func pageIndex(at pt: CGPoint) -> Int { layout.geometry.page(at: pt) }

    func visiblePageIndices(in rect: CGRect) -> [Int] {
        let pinned = tool == .text ? [activeRichPage, richFocus?.page].compactMap { $0 } : []
        return layout.visibleIndices(in: rect, pinned: pinned)
    }

    func updateCurrentPage(center: CGPoint) { layout.updateCurrentPage(center: center) }

    func scrollTo(_ index: Int) { layout.scroll(to: index) }

    /// Encre de chaque page, sélection en cours comprise (coordonnées de page).
    func splitDrawing() -> [UUID: PKDrawing] {
        guard let sel = selection, !sel.strokes.isEmpty else { return inks }
        var r = inks
        r[sel.pageID, default: PKDrawing()].strokes.append(contentsOf: sel.strokes)
        return r
    }

}
