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
        pageIDs = slides.map(\.id)
        pageIDIndex = PageIDIndex(pageIDs)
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

        heights = pageIDs.map(measure)
        computeOrigins()

        var fresh: [UUID: PKDrawing] = [:]
        for id in pageIDs {
            fresh[id] = (keepInk && oldIDs.contains(id)) ? (inks[id] ?? PKDrawing()) : store.loadInk(docID, id)
        }
        inks = fresh
        drawingRevision += 1
        invalidateThumbnails()
        layoutRevision += 1
        if resetUndo { resetHistory() }
        if currentPage >= pageIDs.count { currentPage = max(pageIDs.count - 1, 0) }
    }

    /// Place les pages : à la suite vers le bas (centrées), ou côte à côte (défilement horizontal).
    func computeOrigins() {
        layoutHorizontal = document?.horizontal ?? false
        widths = pageIDs.map { slide($0)?.pageWidth ?? PageMetrics.width }
        let maxW = widths.max() ?? PageMetrics.width
        var p: CGFloat = 0
        if layoutHorizontal {
            origins = widths.map { w in defer { p += w + Self.gap }; return CGPoint(x: p, y: 0) }
            totalSize = CGSize(width: max(p - Self.gap, PageMetrics.width), height: max(heights.max() ?? 0, PageMetrics.minHeight))
        } else {
            origins = zip(widths, heights).map { w, h in defer { p += h + Self.gap }; return CGPoint(x: (maxW - w) / 2, y: p) }
            totalSize = CGSize(width: maxW, height: max(p - Self.gap, PageMetrics.minHeight))
        }
        pageLayoutIndex = PageLayoutIndex(origins: origins,
                                          lengths: layoutHorizontal ? widths : heights,
                                          horizontal: layoutHorizontal)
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

    func pageFrame(_ i: Int) -> CGRect? {
        guard origins.indices.contains(i), widths.indices.contains(i), heights.indices.contains(i) else { return nil }
        return CGRect(origin: origins[i], size: CGSize(width: widths[i], height: heights[i]))
    }

    func pageIndex(at pt: CGPoint) -> Int {
        pageLayoutIndex.page(at: layoutHorizontal ? pt.x : pt.y, gap: Self.gap)
    }

    /// Seules les pages dans la fenêtre et les pages de saisie épinglées
    /// doivent être visitées par le coordinateur lors d'un défilement.
    func visiblePageIndices(in rect: CGRect) -> [Int] {
        let range = pageLayoutIndex.candidates(minimum: layoutHorizontal ? rect.minX : rect.minY,
                                               maximum: layoutHorizontal ? rect.maxX : rect.maxY)
        var indices = Set(range)
        if tool == .text {
            if let id = activeRichPage, let i = pageIDIndex[id] { indices.insert(i) }
            if let id = richFocus?.page, let i = pageIDIndex[id] { indices.insert(i) }
        }
        return indices.sorted()
    }

    func updateCurrentPage(center: CGPoint) {
        let i = pageIndex(at: center)
        if i != currentPage { currentPage = i }
    }

    func scrollTo(_ index: Int) {
        guard pageIDs.indices.contains(index) else { return }
        scrollToken += 1
        scrollRequest = (index, scrollToken)
        currentPage = index
    }

    /// Encre de chaque page, sélection en cours comprise (coordonnées de page).
    func splitDrawing() -> [UUID: PKDrawing] {
        guard let sel = selection, !sel.strokes.isEmpty else { return inks }
        var r = inks
        r[sel.pageID, default: PKDrawing()].strokes.append(contentsOf: sel.strokes)
        return r
    }

}
