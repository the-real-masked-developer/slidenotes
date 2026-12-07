import SwiftUI
import PencilKit
import Observation

struct EditorSelection {
    var pageID: UUID
    var strokes: [PKStroke]            // coordonnées de page, retirés de la toile pendant la sélection
    var boxes: [TextBox]
    var images: [PageImage]
    var photos: [SlidePhoto] = []
    var tables: [PageTable] = []
    var originalObjectOrder: [UUID]? = nil
    var lectureSourcePage: UUID? = nil  // emplacement initial, même après passage sur une autre page
    var bounds: CGRect
    var preview: UIImage?
}

/// Sélection transitoire et geste objet. Les transformations ne dépendent pas du carnet.
@MainActor @Observable
final class EditorSelectionController {
    var selection: EditorSelection?
    var selectedBoxID: UUID?
    var focusBoxID: UUID?
    var lassoPath: [CGPoint] = []
    var lassoPageID: UUID?
    @ObservationIgnored var objectDragging = false
    @ObservationIgnored var onObjectDrag: ((Bool) -> Void)?
    var directDragPreview: CGRect?

    func setDragging(_ active: Bool) {
        guard objectDragging != active else { return }
        objectDragging = active
        onObjectDrag?(active)
    }

    static func rotated(_ value: EditorSelection, by angle: Double) -> EditorSelection {
        var sel = value
        let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: angle).translatedBy(x: -c.x, y: -c.y)
        sel.strokes = sel.strokes.map { var s = $0; s.transform = $0.transform.concatenating(t); return s }
        sel.boxes = sel.boxes.map { var b = $0; b.center = b.center.applying(t); b.rotation = (b.rotation ?? 0) + angle; return b }
        sel.images = sel.images.map { var i = $0; i.center = i.center.applying(t); i.rotation = (i.rotation ?? 0) + angle; return i }
        sel.photos = sel.photos.map { p in
            var q = p
            let center = CGPoint(x: p.frame.midX, y: p.frame.midY).applying(t)
            q.origin = CGPoint(x: center.x - p.frame.width / 2, y: center.y - p.frame.height / 2)
            q.rotation = (p.rotation ?? 0) + angle
            return q
        }
        sel.tables = sel.tables.map { tb in
            var q = tb
            let center = CGPoint(x: tb.frame.midX, y: tb.frame.midY).applying(t)
            q.origin = CGPoint(x: center.x - tb.frame.width / 2, y: center.y - tb.frame.height / 2)
            q.rotation = (tb.rotation ?? 0) + angle
            return q
        }
        return sel
    }
}
