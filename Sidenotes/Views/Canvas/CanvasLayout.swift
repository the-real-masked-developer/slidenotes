import SwiftUI
import PencilKit

extension NotebookCanvas.Coordinator {
    // MARK: Mise en page

    func layout() {
        guard !isLayingOut, !baking, let scroll, let container else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        let w = scroll.bounds.width
        guard w > 0 else { return }

        let widest = max(model.widths.max() ?? PageMetrics.width, PageMetrics.width)
        if abs(w - fittedWidth) > 1 || widest != fittedPage {
            fittedWidth = w
            fittedPage = widest
            let margin: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 48 : 16
            let fit = (w - margin) / widest
            minZoom = fit * 0.22                     // pincer pour voir plusieurs pages d'un coup
            maxZoom = fit * 5
            if scroll.zoomScale != 1 { scroll.zoomScale = 1 }
            zoom = fit
            scroll.minimumZoomScale = minZoom / zoom
            scroll.maximumZoomScale = maxZoom / zoom
        }
        if abs(model.viewZoom - zoom) > 0.001 { DispatchQueue.main.async { [model, zoom] in model.viewZoom = zoom } }
        let pinching = abs(scroll.zoomScale - 1) > 0.0001
        if !pinching {
            let size = CGSize(width: model.totalSize.width * zoom, height: model.totalSize.height * zoom)
            if container.transform != .identity { container.transform = .identity }
            if container.frame != CGRect(origin: .zero, size: size) { container.frame = CGRect(origin: .zero, size: size) }
            if scroll.contentSize != size { scroll.contentSize = size }
            scroll.alwaysBounceHorizontal = model.layoutHorizontal
            scroll.alwaysBounceVertical = !model.layoutHorizontal
        }
        centerContent()
        updateVisiblePages(placeCells: !pinching)
    }

    /// Pages plus étroites que l'écran : toujours centrées (aussi pendant le pincement).
    private func centerContent() {
        guard let scroll else { return }
        let w = scroll.bounds.width
        let contentW = scroll.contentSize.width
        let insetX = model.layoutHorizontal ? 12 : max((w - contentW) / 2, 0)
        let inset = UIEdgeInsets(top: topInset, left: insetX, bottom: scroll.safeAreaInsets.bottom + 90, right: insetX)
        if scroll.contentInset != inset {
            scroll.contentInset = inset
            if !model.layoutHorizontal && contentW <= w { scroll.contentOffset.x = -insetX }
        }
    }

    func pagesChanged() {
        for (id, cell) in cells where model.indexOfPage(id) == nil {
            cell.removeFromSuperview()
            cells[id] = nil
        }
        for cell in cells.values { setInk(cell.ink) }
        layout()
    }

    func updateVisiblePages(placeCells: Bool) {
        guard let scroll, let container else { return }
        let z = max(effectiveZoom, 0.01)
        let viewport = CGRect(x: scroll.contentOffset.x / z, y: scroll.contentOffset.y / z,
                              width: scroll.bounds.width / z, height: scroll.bounds.height / z)
        let visibleRect = viewport.insetBy(dx: -400, dy: -400)
        var visible = Set<UUID>()
        for i in model.visiblePageIndices(in: visibleRect) {
            guard model.pageIDs.indices.contains(i) else { continue }
            let id = model.pageIDs[i]
            guard let frame = model.pageFrame(i), frame.intersects(visibleRect)
                || (model.tool == .text && (model.activeRichPage == id || model.richFocus?.page == id)) else { continue }
            visible.insert(id)
            let cell: PageCell
            if let existing = cells[id] {
                cell = existing
                if placeCells { cell.place(frame: scaled(frame), pageSize: frame.size, zoom: zoom) }
            } else {
                cell = PageCell(model: model, pageID: id)
                configure(cell, draw: drawMode, live: liveMode)
                container.addSubview(cell)
                cells[id] = cell
                cell.place(frame: scaled(frame), pageSize: frame.size, zoom: zoom)
                setInk(cell.ink)
            }
            // Pas de travail Metal sur les pages seulement préchargées.
            let local = frame.intersection(viewport).offsetBy(dx: -frame.minX, dy: -frame.minY)
            cell.markerSource.setMarkerVisible(frame.intersects(viewport), viewport: local)
        }
        for (id, cell) in cells where !visible.contains(id) {
            cell.markerSource.setMarkerVisible(false)
            if erasing?.page == id { cancelErase() }
            cell.removeFromSuperview()
            cells[id] = nil
            model.releaseImages(for: id)
        }
        scheduleCurrentPageUpdate()
    }

    /// Coalescer : jamais de centre capturé avant un réordre, un zoom ou une
    /// demande de défilement. Les écritures Observation restent hors layout UIKit.
    func scheduleCurrentPageUpdate() {
        guard !viewportUpdateScheduled else { return }
        viewportUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.viewportUpdateScheduled = false
            guard let scroll = self.scroll, !self.baking, self.programmaticScrollToken == nil,
                  self.layoutRevision == self.model.layoutRevision,
                  self.scrollToken == (self.model.scrollRequest?.token ?? 0) else { return }
            let center = PageLayoutIndex.viewportCenter(offset: scroll.contentOffset,
                viewport: scroll.bounds.size, occludedTop: self.occludedHeaderHeight,
                zoom: self.effectiveZoom)
            self.model.updateCurrentPage(center: center)
        }
    }

    var occludedHeaderHeight: CGFloat {
        guard let scroll else { return 0 }
        let frame = scroll.convert(scroll.bounds, to: nil)
        return min(max(headerBottom - frame.minY, 0), scroll.bounds.height)
    }

    private func scaled(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * zoom, y: r.minY * zoom, width: r.width * zoom, height: r.height * zoom)
    }

    func scroll(to page: UUID, token: Int) {
        guard programmaticScrollToken == token else { return }
        guard let scroll, let index = model.indexOfPage(page), let frame = model.pageFrame(index) else {
            programmaticScrollToken = nil
            scheduleCurrentPageUpdate()
            return
        }
        let z = effectiveZoom
        // Une page petite à l'écran est centrée ; une grande conserve l'ancrage en haut.
        let animated = !(model.tool == .text && model.richFocus?.page == page)
        let offset: CGPoint
        if model.scrollRequest?.token == token, let target = model.layout.scrollTarget {
            // Centre de la diapo dans la zone disponible, sans changer zoom ni géométrie.
            let x = (frame.minX + target.midX) * z - scroll.bounds.width / 2
            let y = (frame.minY + target.midY) * z - (occludedHeaderHeight + scroll.bounds.height) / 2
            let minX = -scroll.contentInset.left, minY = -scroll.contentInset.top
            let maxX = max(scroll.contentSize.width - scroll.bounds.width + scroll.contentInset.right, minX)
            let maxY = max(scroll.contentSize.height - scroll.bounds.height + scroll.contentInset.bottom, minY)
            offset = CGPoint(x: min(max(x, minX), maxX), y: min(max(y, minY), maxY))
        } else if model.layoutHorizontal {
            let x = frame.width * z < scroll.bounds.width
                ? frame.midX * z - scroll.bounds.width / 2
                : frame.minX * z - scroll.contentInset.left
            let maxX = max(scroll.contentSize.width - scroll.bounds.width + scroll.contentInset.right, -scroll.contentInset.left)
            offset = CGPoint(x: min(max(x, -scroll.contentInset.left), maxX), y: -scroll.contentInset.top)
        } else {
            let height = scroll.bounds.height - occludedHeaderHeight
            let y = frame.height * z < height
                ? frame.midY * z - (occludedHeaderHeight + scroll.bounds.height) / 2
                : frame.minY * z - scroll.contentInset.top + 8
            let maxY = max(scroll.contentSize.height - scroll.bounds.height + scroll.contentInset.bottom, -scroll.contentInset.top)
            offset = CGPoint(x: scroll.contentOffset.x, y: min(max(y, -scroll.contentInset.top), maxY))
        }
        let moves = hypot(offset.x - scroll.contentOffset.x, offset.y - scroll.contentOffset.y) > 0.5
        scroll.setContentOffset(offset, animated: animated && moves)
        if !animated || !moves {
            programmaticScrollToken = nil
            scheduleCurrentPageUpdate()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        programmaticScrollToken = nil
        scheduleCurrentPageUpdate()
    }

}
