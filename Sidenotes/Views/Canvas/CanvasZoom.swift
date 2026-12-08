import SwiftUI
import PencilKit

extension NotebookCanvas.Coordinator {
    // MARK: Zoom (pincement fluide, puis rendu net à la nouvelle échelle)

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        programmaticScrollToken = nil
        cancelErase()
        pagePullArmed = false
        model.pullProgress = 0
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        pagePullArmed = false
        hideHover()
        layout()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard let scroll, abs(scale - 1) > 0.0001 else { return }
        let offset = scroll.contentOffset
        baking = true
        UIView.performWithoutAnimation {
            zoom = min(max(zoom * scale, minZoom), maxZoom)
            scroll.zoomScale = 1
            scroll.minimumZoomScale = minZoom / zoom
            scroll.maximumZoomScale = maxZoom / zoom
            container?.transform = .identity
        }
        baking = false
        layout()
        let w = scroll.bounds.width
        let centeredX = scroll.contentSize.width <= w ? -scroll.contentInset.left : offset.x
        scroll.contentOffset = CGPoint(x: centeredX, y: offset.y)
        layout()
    }

}
