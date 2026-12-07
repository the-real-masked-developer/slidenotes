import SwiftUI
import PencilKit
import PDFKit
import UIKit

/// Export à la demande : fond PDF identique au carnet, objets compatibles éditables.
@MainActor
enum GoodnotesExporter {
    static func export(title: String, pages: [ExportPage], to url: URL) async throws {
        guard let first = pages.first else { throw GoodnotesArchive.Failure.invalidPage }
        let preview = ImageRenderer(content: PageRenderView(page: first).environment(\.colorScheme, .light))
        preview.proposedSize = ProposedViewSize(width: first.content.width, height: first.content.minHeight)
        preview.scale = 0.25
        guard let thumb = preview.uiImage?.jpegData(compressionQuality: 0.8) else {
            throw GoodnotesArchive.Failure.invalidPage
        }
        var converted: [GoodnotesArchive.Page] = []
        converted.reserveCapacity(pages.count)
        for page in pages {
            try Task.checkCancellation()
            converted.append(try convert(page))
            await Task.yield()
        }
        let snapshot = converted
        try await Task.detached(priority: .userInitiated) {
            try GoodnotesArchive.write(title: title, pages: snapshot, thumbnail: thumb, to: url)
        }.value
    }

    private static func convert(_ page: ExportPage) throws -> GoodnotesArchive.Page {
        let original = page.content
        // Preserve the actual SwiftUI layout, including older pages taller than A4.
        let measure = ImageRenderer(content: PageContentView(content: original))
        measure.proposedSize = ProposedViewSize(width: original.width, height: original.minHeight)
        var size = CGSize.zero
        measure.render { measured, _ in size = measured }
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw GoodnotesArchive.Failure.invalidPage
        }

        // Goodnotes est un format propriétaire : son mode de fusion et
        // l'opacité réelle ne sont pas garantis. Fixer la composition validée
        // dans le fond PDF ; l'original Sidenotes reste entièrement éditable.
        let marks = page.drawing.strokes.filter(InkOrder.isHighlight)
        let writing = page.drawing.strokes.filter { !InkOrder.isHighlight($0) }
        let front = original.images.filter { $0.plane == 2 }
        let overlapsWriting = front.contains { img in
            writing.contains { $0.renderBounds.intersects(img.frame.rotatedBounds(img.rotation)) }
        }
        let overlapsMarkerWriting = marks.contains { mark in
            writing.contains { $0.renderBounds.intersects(mark.renderBounds) }
        }
        let bakeWriting = overlapsWriting || overlapsMarkerWriting
        // Sur une page claire simple, conserver l'export natif éditable déjà
        // disponible. Goodnotes contrôle alors son propre mode de fusion.
        let complexMarker = !marks.isEmpty && (original.tone.isDark || overlapsMarkerWriting
            || original.pdfPage != nil || original.cover != nil || original.cropped != nil
            || !original.text.isEmpty || !original.blocks.isEmpty
            || (original.richText?.length ?? 0) > 0 || !page.textBoxes.isEmpty
            || !original.images.isEmpty || !original.photos.isEmpty || !original.tables.isEmpty)
        let needsComposition = complexMarker || original.images.contains { $0.plane == 0 }
            || overlapsWriting || (!front.isEmpty && (!page.textBoxes.isEmpty || !original.photos.isEmpty || !original.tables.isEmpty))
        if needsComposition {
            var content = original
            content.minHeight = size.height
            content.pdfDrawnBelow = false
            content.coverDrawnBelow = false
            content.hiddenCaption = nil
            content.pendingOCR = []
            content.pendingNotes = []
            content.editingTables = false
            let baked = PKDrawing(strokes: (bakeWriting ? writing : []) + marks)
            let background = PageRenderView(page: ExportPage(content: content, textBoxes: page.textBoxes, drawing: baked))
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .environment(\.colorScheme, .light)
            let pdf = try backgroundPDF(background, size: size)
            let editable = PKDrawing(strokes: bakeWriting ? [] : writing)
            return .init(size: size, background: pdf, pictures: [],
                         ink: try strokes(editable), texts: [])
        }

        // Keep complex or overlapping rotated objects in the background rather than
        // dropping them or changing their stacking order. Editable ink stays separate.
        let hasRotation = original.images.contains { abs($0.rotation ?? 0) > 0.0001 }
            || original.photos.contains { abs($0.rotation ?? 0) > 0.0001 }
            || page.textBoxes.contains { abs($0.rotation ?? 0) > 0.0001 }
            || original.tables.contains { abs($0.rotation ?? 0) > 0.0001 }
        var pictures: [GoodnotesArchive.Picture] = []
        var texts: [GoodnotesArchive.TextObject] = []
        var background = original
        var staticBoxes = page.textBoxes
        var hiddenPhotos = Set<UUID>()

        // L'archive native sépare encore images et textes : ne pas inventer
        // un ordre éditable incompatible avec les calques explicitement choisis.
        let hasCustomOrder = original.images.contains { $0.layerOrder != nil }
            || original.photos.contains { $0.layerOrder != nil }
            || original.tables.contains { $0.layerOrder != nil }
            || page.textBoxes.contains { $0.layerOrder != nil }
        if !hasRotation && !hasCustomOrder && !page.textBoxes.contains(where: { $0.lectureNoteLayout != nil }) {
            // Editable images are extracted without altering the source model.
            for image in original.images {
                guard let ui = original.imageFiles[image.id], let data = ui.pngData() else {
                    throw GoodnotesArchive.Failure.invalidObject
                }
                pictures.append(.init(rect: image.frame, png: data))
            }
            background.images = []
            background.imageFiles = [:]

            for photo in original.photos {
                guard let ui = original.photoFiles[photo.id], let data = photoPNG(ui, photo: photo) else {
                    throw GoodnotesArchive.Failure.invalidObject
                }
                // PhotoElementView is centered on the measured object frame; its
                // actual height can differ slightly from the estimated caption height.
                let renderer = ImageRenderer(content: PhotoElementView(photo: photo, image: ui))
                renderer.proposedSize = ProposedViewSize(width: photo.width, height: nil)
                var height: CGFloat = 0
                renderer.render { measured, _ in height = measured.height }
                guard height.isFinite, height >= photo.imageHeight else {
                    throw GoodnotesArchive.Failure.invalidObject
                }
                let rect = CGRect(x: photo.frame.midX - photo.width / 2,
                                  y: photo.frame.midY - height / 2,
                                  width: photo.width, height: photo.imageHeight)
                pictures.append(.init(rect: rect, png: data))
                hiddenPhotos.insert(photo.id)
            }

            // Native text objects. AI bold spans are preserved in RTF; their
            // decorative lavender background is not a native Goodnotes text style.
            staticBoxes = []
            for box in page.textBoxes where !box.plainText.isEmpty {
                let fit = box.fitted(pageHeight: original.minHeight)
                let center = box.autoFit == true
                    ? CGPoint(x: fit.frame.midX, y: fit.frame.midY) : box.center
                let h = max(fit.frame.height - 12, 1)
                let rect = CGRect(x: center.x - box.width / 2, y: center.y - fit.frame.height / 2 + 6,
                                  width: box.width, height: h)
                let color = UIColor(Color(hex: box.colorHex))
                let fontSize = fit.fontSize * CGFloat(GoodnotesArchive.scale)
                let attributed = NSMutableAttributedString(string: "")
                if box.ai == true {
                    let parts = box.text.components(separatedBy: "**")
                    for (i, part) in parts.enumerated() {
                        attributed.append(NSAttributedString(string: part, attributes: [
                            .font: NoteFonts.uiFont(box.fontFamily, size: fontSize, bold: i % 2 != 0),
                            .foregroundColor: color
                        ]))
                    }
                } else {
                    attributed.append(NSAttributedString(string: box.text, attributes: [
                        .font: NoteFonts.uiFont(box.fontFamily, size: fontSize), .foregroundColor: color
                    ]))
                }
                let rtf = try attributed.data(from: NSRange(location: 0, length: attributed.length),
                                               documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                texts.append(.init(rect: rect, rtf: rtf))
            }
        }

        // Keep original dimensions even when extracting an image that previously
        // determined the height. No artificial inset: paper reaches the page edges.
        background.minHeight = size.height
        background.pdfDrawnBelow = false
        background.hiddenCaption = nil
        background.pendingOCR = []
        background.pendingNotes = []
        background.editingTables = false
        let view = GoodnotesBackground(content: background, boxes: staticBoxes,
                                      hiddenPhotos: hiddenPhotos, size: size)
        let pdf = try backgroundPDF(view.environment(\.colorScheme, .light), size: size)
        let ink = try strokes(PKDrawing(strokes: writing + marks))
        return .init(size: size, background: pdf, pictures: pictures, ink: ink, texts: texts)
    }

    /// Goodnotes redimensionne les PNG dans leur rectangle : inclure les marges du cadre
    /// dans l'image exportée pour préserver les proportions et l'édition de la diapo.
    private static func photoPNG(_ image: UIImage, photo: SlidePhoto) -> Data? {
        guard photo.slot != nil, photo.slotFrameAspect != nil else { return image.pngData() }
        let frame = CGRect(x: 0, y: 0, width: photo.width, height: photo.imageHeight)
        guard frame.width > 0, frame.height > 0, frame.width.isFinite, frame.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { return nil }
        let longest = max(image.size.width, image.size.height) * image.scale
        let scale = min(1, longest / max(frame.width, frame.height))
        let size = CGSize(width: max(1, (frame.width * scale).rounded()), height: max(1, (frame.height * scale).rounded()))
        // Pas de réduction à la taille écran : garder la résolution source, avec une borne de sécurité.
        let factor = min(8192 / max(size.width, size.height), max(1, longest / max(size.width, size.height)))
        let output = CGSize(width: max(1, (size.width * factor).rounded()), height: max(1, (size.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: output, format: format).image { context in
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: output))
            let rect = LectureGrid.fit(aspect: image.size.width / image.size.height, in: CGRect(origin: .zero, size: output))
            image.draw(in: rect)
        }.pngData()
    }

    private static func backgroundPDF<V: View>(_ view: V, size: CGSize) throws -> Data {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(size)
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
            throw GoodnotesArchive.Failure.invalidPage
        }
        var bounds = CGRect(origin: .zero, size: size)
        guard let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
            throw GoodnotesArchive.Failure.invalidPage
        }
        var rendered = false
        renderer.render { measured, draw in
            guard abs(measured.width - size.width) < 0.5,
                  abs(measured.height - size.height) < 0.5 else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            rendered = true
        }
        context.closePDF()
        let pdf = output as Data
        guard rendered, let document = PDFDocument(data: pdf), document.pageCount == 1 else {
            throw GoodnotesArchive.Failure.invalidPage
        }
        return pdf
    }

    private static func strokes(_ drawing: PKDrawing) throws -> [GoodnotesArchive.Ink] {
        var result: [GoodnotesArchive.Ink] = []
        for stroke in drawing.strokes {
            let path = stroke.path
            guard !path.isEmpty else { continue }
            let color = stroke.ink.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if !color.getRed(&r, green: &g, blue: &b, alpha: &a) {
                var white: CGFloat = 0
                guard color.getWhite(&white, alpha: &a) else { throw GoodnotesArchive.Failure.invalidObject }
                r = white; g = white; b = white
            }
            let rgba = [r, g, b, a].map { min(1, max(0, Double($0))) }
            let factor = sqrt(abs(stroke.transform.a * stroke.transform.d - stroke.transform.b * stroke.transform.c))
            // Respect partial erasures: export only the visible path ranges.
            let ranges = stroke.mask == nil ? [CGFloat(0)...CGFloat(path.count - 1)] : stroke.maskedPathRanges
            for range in ranges {
                var points: [CGPoint] = []
                var widths: [CGFloat] = []
                func append(_ point: PKStrokePoint) {
                    points.append(point.location.applying(stroke.transform))
                    widths.append(max(0.01, sqrt(max(0, point.size.width * point.size.height)) * factor))
                }
                if range.lowerBound == range.upperBound {
                    append(path.interpolatedPoint(at: range.lowerBound))
                } else {
                    for point in path.interpolatedPoints(in: range, by: .distance(1)) {
                        append(point)
                    }
                    // Make sure the final point is included.
                    let end = path.interpolatedPoint(at: range.upperBound)
                    if points.last != end.location.applying(stroke.transform) { append(end) }
                }
                guard !points.isEmpty else { continue }
                let sorted = widths.sorted()
                let width = sorted[sorted.count / 2]
                result.append(.init(points: points, width: width, rgba: rgba, highlight: InkOrder.isHighlight(stroke)))
            }
        }
        return result
    }
}

private struct GoodnotesBackground: View {
    let content: PageContent
    let boxes: [TextBox]
    let hiddenPhotos: Set<UUID>
    let size: CGSize

    var body: some View {
        PageContentView(content: content, exportHiddenPhotoImages: hiddenPhotos, textBoxes: boxes)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}
