import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    func rotateSelection(by angle: Double) {
        guard var sel = selection, abs(angle) > 0.0001 else { return }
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
        sel.bounds = selectionBounds(of: sel)
        selection = sel
        invalidateThumbnails()
        renderPreview()
        scheduleSave()
    }

    /// Écrire dans le tableau sélectionné : outil Texte, curseur dans la première case.
    func editSelectedTable() {
        guard let t = selection?.tables.first else { return }
        finalizeSelection()
        tool = .text
        focusTableCell = CellRef(table: t.id, row: 0, column: 0)
    }

    /// Tableau sélectionné seul : réglages (en-tête, couleurs, lignes, colonnes).
    /// Modifie la photo sélectionnée (taille de son texte, de ses notes…) ; la sélection suit sa nouvelle taille.
    func updateSelectedPhoto(_ change: (inout SlidePhoto) -> Void) {
        guard var sel = selection, sel.photos.count == 1 else { return }
        let before = sel.photos[0]
        change(&sel.photos[0])
        guard sel.photos[0] != before else { return }
        sel.bounds = selectionBounds(of: sel)
        selection = sel
        renderPreview()
        scheduleSave()
    }

    func updateSelectedTable(_ change: (inout PageTable) -> Void) {
        guard var sel = selection, sel.tables.count == 1 else { return }
        change(&sel.tables[0])
        sel.bounds = selectionBounds(of: sel)
        selection = sel
        renderPreview()
        scheduleSave()
    }

    func startSelection(_ sel: Selection) {
        var s = sel
        if s.originalObjectOrder != nil, s.photos.contains(where: { $0.slot != nil }) { s.lectureSourcePage = s.pageID }
        s.bounds = selectionBounds(of: s)
        selection = s
        keepSelectionInPage()                    // collé, dupliqué : dans la page (réduit s'il est trop grand)
        invalidateThumbnails()
        renderPreview()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func frame(of box: TextBox, pageHeight: CGFloat = PageMetrics.minHeight) -> CGRect {
        if let layout = box.lectureNoteLayout { return layout.bounds }
        if box.autoFit == true || box.ai == true { return box.fitted(pageHeight: pageHeight).frame }
        let charsPerLine = max(box.width / (box.fontSize * 0.52), 1)
        let lines = box.text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { max(1, Int(ceil(CGFloat($0.count) / charsPerLine))) }.reduce(0, +)
        let h = max(CGFloat(max(lines, 1)) * box.fontSize * 1.3 + 12, box.boxHeight ?? 0)
        return CGRect(x: box.center.x - box.width / 2 - 6, y: box.center.y - h / 2, width: box.width + 12, height: h)
    }

    /// Cadre avant ajustement à la page : préserve la taille de police voulue lors du déplacement.
    static func unfittedBoxFrame(_ b: TextBox) -> CGRect {
        if let layout = b.lectureNoteLayout { return layout.bounds }
        let natural = b.height(fontSize: b.fontSize)
        if b.autoFit == true || b.ai == true {
            return CGRect(x: b.center.x - b.width / 2 - 6, y: b.center.y - natural / 2,
                          width: b.width + 12, height: max(natural, b.boxHeight ?? 0))
        }
        return frame(of: b)
    }

    func selectionBounds(of s: Selection) -> CGRect {
        var r = CGRect.null
        let height = slide(s.pageID)?.pageMinHeight ?? PageMetrics.minHeight
        for st in s.strokes { r = r.union(st.renderBounds) }
        for b in s.boxes { r = r.union(Self.frame(of: b, pageHeight: height).rotatedBounds(b.rotation)) }
        for i in s.images { r = r.union(i.frame.rotatedBounds(i.rotation)) }
        for p in s.photos { r = r.union(p.frame.rotatedBounds(p.rotation)) }
        for t in s.tables { r = r.union(t.frame.rotatedBounds(t.rotation)) }
        return r.isNull ? .zero : r.insetBy(dx: -4, dy: -4)
    }

    /// Aperçu de la sélection (encre + textes + images) affiché pendant les manipulations.
    func renderPreview() {
        guard let sel = selection, sel.bounds.width > 0, sel.bounds.height > 0 else { return }
        var inkImage = UIImage()
        let writing = PKDrawing(strokes: sel.strokes.filter { !InkOrder.isHighlight($0) })
        let marks = sel.strokes.filter(InkOrder.isHighlight)
        if !writing.strokes.isEmpty {
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                inkImage = writing.image(from: sel.bounds, scale: 2)
            }
        }
        var files: [UUID: UIImage] = [:]
        for img in sel.images { files[img.id] = UIImage(contentsOfFile: store.pageImageURL(docID, img.id).path) }
        for ph in sel.photos { files[ph.id] = UIImage(contentsOfFile: store.paths.photoCropped(docID, ph.id).path) }
        let view = SelectionPreviewContent(selection: sel, ink: writing.strokes.isEmpty ? nil : inkImage, files: files,
                                           pageHeight: slide(sel.pageID)?.pageMinHeight ?? PageMetrics.minHeight)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let base = renderer.uiImage, !marks.isEmpty {
            let dark = document.flatMap { doc in slide(sel.pageID).map { PaperSpec.of($0, in: doc).tone.isDark } } ?? false
            selection?.preview = GPenMarkerRenderer.composite(base, marks: marks, rect: sel.bounds, dark: dark, scale: 2)
        } else {
            selection?.preview = renderer.uiImage
        }
    }

    /// Applique le nouveau cadre (déplacement + mise à l'échelle uniforme). L'épaisseur des traits est conservée.
    func transformSelection(to rect: CGRect) {
        guard selection != nil else { return }
        applySelectionTransform(to: rect)
        relocateSelectionIfNeeded()
        if var s = selection {
            s.bounds = selectionBounds(of: s)
            selection = s
        }
        keepSelectionInPage()
        if var s = selection {
            s.bounds = selectionBounds(of: s)
            selection = s
            // Une diapo seule se réinsère au lâcher, pas au prochain toucher.
            if s.photos.count == 1, s.boxes.isEmpty, s.images.isEmpty, s.tables.isEmpty, s.strokes.isEmpty,
               let source = s.lectureSourcePage, let slot = s.photos[0].slot {
                let photo = s.photos[0]
                let center = CGPoint(x: photo.origin.x + photo.width / 2, y: photo.origin.y + photo.imageHeight / 2)
                let destinationSlot = slide(s.pageID)?.lecture.flatMap { LectureGrid.slot(at: center, in: $0.frames) }
                if s.pageID != source || (destinationSlot != nil && destinationSlot != slot) {
                    finalizeSelection()
                    relayout()
                    return
                }
            }
        }
        invalidateThumbnails()
        renderPreview()
        scheduleSave()
        if let s = selection, let pi = indexOfPage(s.pageID), s.bounds.maxY > heights[pi] { relayout() }
    }

    /// Page de taille fixe : la sélection (déplacée, agrandie, collée) reste dans sa page ;
    /// plus grande que la page, elle est réduite. Une page déjà plus longue (ancienne version) garde sa longueur.
    func keepSelectionInPage() {
        guard let sel = selection, let s = slide(sel.pageID) else { return }
        let b = sel.bounds
        guard b.width > 0, b.height > 0 else { return }
        let W = s.pageWidth
        let H = max(s.pageMinHeight, displaySize(of: sel.pageID).height)
        let inset: CGFloat = 2
        let k = min(1, (W - 2 * inset) / b.width, (H - 2 * inset) / b.height)
        var r = b
        if k < 0.999 {
            r = CGRect(x: b.midX - b.width * k / 2, y: b.midY - b.height * k / 2, width: b.width * k, height: b.height * k)
        }
        r.origin.x = min(max(r.minX, inset), W - inset - r.width)
        r.origin.y = min(max(r.minY, inset), H - inset - r.height)
        guard k < 0.999 || abs(r.minX - b.minX) > 0.5 || abs(r.minY - b.minY) > 0.5 else { return }
        applySelectionTransform(to: r)
    }

    /// Applique un nouveau cadre à la sélection. Coins : proportionnel. Côtés : largeur OU hauteur seulement
    /// (photo / image étirée, zone de texte plus large ou plus haute : le texte se réorganise, sa taille ne change pas).
    private func applySelectionTransform(to rect: CGRect) {
        guard var sel = selection, sel.bounds.width > 0, sel.bounds.height > 0 else { return }
        let sx = rect.width / sel.bounds.width, sy = rect.height / sel.bounds.height
        let moveOnly = abs(sx - 1) < 0.001 && abs(sy - 1) < 0.001
        let o = sel.bounds.origin, n = rect.origin
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: n.x + (p.x - o.x) * sx, y: n.y + (p.y - o.y) * sy) }

        sel.strokes = sel.strokes.map { stroke in
            if moveOnly || stroke.mask != nil {
                // Simple déplacement (ou trait gommé partiellement) : on garde le tracé tel quel.
                var c = stroke
                c.transform = stroke.transform
                    .concatenating(CGAffineTransform(translationX: -o.x, y: -o.y))
                    .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                    .concatenating(CGAffineTransform(translationX: n.x, y: n.y))
                return c
            }
            // Redimensionnement : on recalcule la position des points SANS toucher à leur épaisseur.
            let pts = stroke.path.map { p in
                PKStrokePoint(location: map(p.location.applying(stroke.transform)), timeOffset: p.timeOffset,
                              size: p.size, opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude)
            }
            return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: pts, creationDate: stroke.path.creationDate),
                            transform: .identity, mask: nil)
        }
        sel.boxes = sel.boxes.map { b in
            guard !moveOnly else { var c = b; c.center = map(b.center); return c }
            // La police garde sa taille : la zone change de largeur / hauteur et le texte se réorganise.
            let f = Self.frame(of: b, pageHeight: slide(sel.pageID)?.pageMinHeight ?? PageMetrics.minHeight)
            let topLeft = map(CGPoint(x: f.minX, y: f.minY))
            var c = b
            c.width = max(40, f.width * sx - 12)
            let h = f.height * sy
            if abs(sy - 1) > 0.001 { c.boxHeight = h > Self.textHeight(of: c) + 1 ? h : nil }
            Self.place(&c, top: topLeft.y, midX: topLeft.x + (c.width + 12) / 2)
            return c
        }
        sel.photos = sel.photos.map { p in
            var c = p
            c.origin = map(p.origin)
            c.width = max(60, p.width * sx)
            // Photo étirée (sauf une diapo dans son cadre : elle garde ses proportions et se réajuste au cadre).
            if abs(sx - sy) > 0.001 && p.slot == nil { c.aspect = c.width / max(p.imageHeight * sy, 1) }
            return c
        }
        sel.images = sel.images.map { i in
            var c = i
            c.center = map(i.center)
            c.width = max(20, i.width * sx)
            if abs(sx - sy) > 0.001 { c.aspect = c.width / max(i.height * sy, 1) }        // image étirée
            return c
        }
        sel.tables = sel.tables.map { t in
            var c = t
            c.origin = map(t.origin)
            if abs(sx - 1) > 0.001 { c.columnWidths = t.columnWidths.map { max(24, $0 * sx) } }   // la police garde sa taille
            return c
        }
        sel.bounds = moveOnly ? rect : selectionBounds(of: sel)
        selection = sel
    }

    /// Hauteur du texte seul d'une zone (sans la hauteur choisie à la main).
    static func textHeight(of box: TextBox) -> CGFloat {
        var b = box
        b.boxHeight = nil
        return frame(of: b).height
    }

    /// Place une zone de texte par son bord haut et son milieu horizontal.
    static func place(_ box: inout TextBox, top: CGFloat, midX: CGFloat) {
        if box.autoFit == true || box.ai == true {
            box.center = CGPoint(x: midX, y: top + box.height(fontSize: box.fontSize) / 2)
        } else {
            box.center = CGPoint(x: midX, y: top + frame(of: box).height / 2)
        }
    }

    /// Sélection glissée sur une autre page (au-dessus ou en dessous) : elle appartient désormais à cette page,
    /// où elle reste visible et sélectionnable.
    private func relocateSelectionIfNeeded() {
        guard var sel = selection, let pi = indexOfPage(sel.pageID), let from = pageFrame(pi) else { return }
        let center = CGPoint(x: from.minX + sel.bounds.midX, y: from.minY + sel.bounds.midY)
        let ti = pageIndex(at: center)
        guard ti != pi, pageIDs.indices.contains(ti), let to = pageFrame(ti),
              slide(pageIDs[ti])?.isCover == false else { return }
        let dx = from.minX - to.minX, dy = from.minY - to.minY
        let shift = CGAffineTransform(translationX: dx, y: dy)
        sel.strokes = sel.strokes.map { var c = $0; c.transform = $0.transform.concatenating(shift); return c }
        sel.boxes = sel.boxes.map { var c = $0; c.center = c.center.applying(shift); return c }
        sel.images = sel.images.map { var c = $0; c.center = c.center.applying(shift); return c }
        sel.photos = sel.photos.map { var c = $0; c.origin = c.origin.applying(shift); return c }
        sel.tables = sel.tables.map { var c = $0; c.origin = c.origin.applying(shift); return c }
        sel.bounds = sel.bounds.offsetBy(dx: dx, dy: dy)
        sel.pageID = pageIDs[ti]
        sel.originalObjectOrder = nil
        for i in sel.boxes.indices { sel.boxes[i].layerOrder = nil }
        for i in sel.images.indices { sel.images[i].layerOrder = nil }
        for i in sel.photos.indices { sel.photos[i].layerOrder = nil }
        for i in sel.tables.indices { sel.tables[i].layerOrder = nil }
        selection = sel
        if directDragPreview == nil { UISelectionFeedbackGenerator().selectionChanged() }
    }

    func recolorSelection(_ hex: String) {
        guard var sel = selection else { return }
        let color = UIColor(Color(hex: hex))
        sel.strokes = sel.strokes.map { st in
            var c = st
            // Un surligneur garde sa transparence (et reste donc sous l'écriture).
            let alpha: CGFloat = InkOrder.isHighlight(st) ? st.ink.color.cgColor.alpha : 1
            c.ink = PKInk(st.ink.inkType, color: color.withAlphaComponent(alpha))
            return c
        }
        sel.boxes = sel.boxes.map { var c = $0; c.colorHex = hex; return c }
        sel.tables = sel.tables.map { var c = $0; c.colorHex = hex; return c }
        selection = sel
        renderPreview()
    }

    /// Duplique : l'original reste en place, la copie (sélectionnée) est décalée.
    func duplicateSelection() {
        guard let sel = selection, let pi = indexOfPage(sel.pageID) else { return }
        inks[sel.pageID, default: PKDrawing()].strokes.append(contentsOf: sel.strokes)
        textBoxes[sel.pageID, default: []] += sel.boxes
        pageImages[sel.pageID, default: []] += sel.images
        pagePhotos[sel.pageID, default: []] += sel.photos
        if !sel.tables.isEmpty { setTables(tables(sel.pageID) + sel.tables, on: sel.pageID) }
        drawingRevision += 1
        var copy = sel
        copy.originalObjectOrder = nil
        copy.lectureSourcePage = nil
        copy.tables = sel.tables.map { var c = $0; c.id = UUID(); c.layerOrder = nil; return c }
        copy.photos = sel.photos.map { ph in
            var c = ph
            c.id = UUID()
            c.layerOrder = nil
            c.slot = nil                                     // la copie d'une diapo encadrée est libre
            for (a, b) in [(store.paths.photoCropped(docID, ph.id), store.paths.photoCropped(docID, c.id)),
                           (store.paths.photoOriginal(docID, ph.id), store.paths.photoOriginal(docID, c.id))] {
                try? FileManager.default.copyItem(at: a, to: b)
            }
            return c
        }
        copy.boxes = sel.boxes.map { var c = $0; c.id = UUID(); c.layerOrder = nil; return c }
        copy.images = sel.images.map { img in
            var c = img
            c.id = UUID()
            try? FileManager.default.copyItem(at: store.pageImageURL(docID, img.id), to: store.pageImageURL(docID, c.id))
            return c
        }
        selection = copy
        commit()
        transformSelection(to: sel.bounds.offsetBy(dx: 24, dy: 24))
    }

}
