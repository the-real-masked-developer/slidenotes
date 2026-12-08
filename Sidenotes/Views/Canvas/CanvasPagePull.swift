import SwiftUI
import PencilKit

extension NotebookCanvas.Coordinator {
    // MARK: Tirer au-delà de la dernière page → nouvelle page

    /// Distance tirée au-delà de la fin du carnet (vers le bas, ou vers la droite en défilement horizontal).
    private func overscroll(_ s: UIScrollView) -> CGFloat {
        let i = s.adjustedContentInset
        if model.layoutHorizontal {
            return PagePullMath.overscroll(offset: s.contentOffset.x, viewport: s.bounds.width,
                                           content: s.contentSize.width, leading: i.left, trailing: i.right)
        }
        return PagePullMath.overscroll(offset: s.contentOffset.y, viewport: s.bounds.height,
                                       content: s.contentSize.height, leading: i.top, trailing: i.bottom)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        programmaticScrollToken = nil
        pagePullArmed = !baking && !scrollView.isZooming && !scrollView.isZoomBouncing
            && scrollView.pinchGestureRecognizer?.state != .began
            && scrollView.pinchGestureRecognizer?.state != .changed
        model.pullProgress = 0
    }

    private func pagePullProgress(_ s: UIScrollView) -> CGFloat {
        let pinch = s.pinchGestureRecognizer?.state
        let blocked = baking || s.isZooming || s.isZoomBouncing || pinch == .began || pinch == .changed
        if blocked { pagePullArmed = false }
        let translation = s.panGestureRecognizer.translation(in: s)
        let forward = model.layoutHorizontal ? -translation.x : -translation.y
        let cross = model.layoutHorizontal ? translation.y : translation.x
        return PagePullMath.progress(armed: pagePullArmed && !blocked,
                                     overscroll: overscroll(s), forward: forward,
                                     cross: cross, threshold: Self.pullDistance)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if erasing == nil { hideHover() }
        // UIScrollView peut appeler son délégué synchroniquement lors
        // du retour à zoomScale = 1. Ne pas replacer les pages au milieu
        // de la transaction de consolidation.
        guard !baking else { return }
        updateVisiblePages(placeCells: abs(scrollView.zoomScale - 1) < 0.0001)
        let p = scrollView.isDragging ? pagePullProgress(scrollView) : 0
        if abs(p - model.pullProgress) > 0.02 || (p == 0) != (model.pullProgress == 0) {
            if p >= 1 && model.pullProgress < 1 { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            model.pullProgress = p
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let add = pagePullProgress(scrollView) >= 1 && !model.pageIDs.isEmpty
        pagePullArmed = false
        model.pullProgress = 0
        if add {
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.scroll, !scroll.isZooming, !scroll.isZoomBouncing else { return }
                self.model.addPageAtEnd()
            }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        pagePullArmed = false
        model.pullProgress = 0
    }

}
