import SwiftUI

/// Couverture rendue en PDF vectoriel : à l'écran, elle est dessinée en tuiles nettes (comme une page PDF importée),
/// donc le titre reste net à tous les zooms. Mémorisée tant que rien ne change (titre, couleur, style, étiquette, papier).
@MainActor
enum CoverPDF {
    private static var cache: [String: CGPDFDocument] = [:]

    static func document(for cover: CoverInfo, tone: PaperTone) -> CGPDFDocument? {
        let key = [cover.title, cover.colorHex, String(cover.date.timeIntervalSince1970), cover.font ?? "",
                   cover.style ?? "", cover.label ?? "", tone.rawValue].joined(separator: "\u{1F}")
        if let d = cache[key] { return d }
        let renderer = ImageRenderer(content: CoverPageView(cover: cover, tone: tone))
        renderer.proposedSize = ProposedViewSize(width: PageMetrics.width, height: PageMetrics.minHeight)
        let data = NSMutableData()
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
        }
        guard data.length > 0, let provider = CGDataProvider(data: data as CFData),
              let doc = CGPDFDocument(provider), doc.numberOfPages == 1 else { return nil }
        if cache.count >= 8 { cache.removeAll() }
        cache[key] = doc
        return doc
    }
}
