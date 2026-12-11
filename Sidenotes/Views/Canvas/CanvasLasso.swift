import SwiftUI
import PencilKit

extension NotebookCanvas.Coordinator {
    // MARK: Lasso : filtrage au niveau UIKit, jamais une approximation du type de toucher.

    func beginLasso(_ touch: UITouch) -> Bool {
        guard model.tool == .lasso, !blocksInk, !toolOptionsOpen, scroll?.isZooming != true else { return false }
        for (id, cell) in cells {
            let p = touch.location(in: cell)
            guard cell.bounds.contains(p), touch.type == .pencil || (touch.type == .direct && model.fingerLasso(on: id)) else { continue }
            let q = CGPoint(x: p.x / zoom, y: p.y / zoom)
            // Laisser les poignées et les commandes de la sélection courante traiter leurs propres gestes.
            guard model.selection?.pageID != id else { return false }
            cell.cancelLiveHandoff()
            lassoOrigin = q
            model.lassoPageID = id
            model.lassoPath = [q]
            return true
        }
        return false
    }

    func moveLasso(_ touch: UITouch) {
        guard let id = model.lassoPageID, let cell = cells[id], let origin = lassoOrigin else { return }
        let p = touch.location(in: cell)
        let q = CGPoint(x: p.x / zoom, y: p.y / zoom)
        if model.lassoShape == .rectangle {
            model.lassoPath = [origin, CGPoint(x: q.x, y: origin.y), q, CGPoint(x: origin.x, y: q.y), origin]
        } else {
            model.lassoPath.append(q)
        }
    }

    func endLasso(_ touch: UITouch) {
        guard let id = model.lassoPageID, let origin = lassoOrigin, let cell = cells[id] else { cancelLasso(); return }
        moveLasso(touch)
        let polygon = model.lassoPath
        let p = touch.location(in: cell)
        let distance = hypot(p.x - origin.x * zoom, p.y - origin.y * zoom)
        cancelLasso()
        if polygon.count > 2, GPenTMath.bounds(polygon).width * zoom > 3 || GPenTMath.bounds(polygon).height * zoom > 3 {
            model.select(polygon: polygon, on: id)
        } else if distance < 3 {
            model.touchPhoto(at: origin, on: id)
        }
    }

    func cancelLasso() {
        lassoOrigin = nil
        model.lassoPageID = nil
        model.lassoPath = []
    }

}
