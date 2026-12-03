import SwiftUI
import PencilKit
import PDFKit

/// Rendu des pages (même vue SwiftUI qu'à l'écran) vers PDF ou PNG.
struct ExportPage {
    let content: PageContent
    let textBoxes: [TextBox]
    let drawing: PKDrawing
}

@MainActor
enum PageExporter {
    typealias Page = ExportPage

    private static func renderer(_ page: Page, title: String, number: Int) -> ImageRenderer<PageRenderView> {
        let r = ImageRenderer(content: PageRenderView(page: page, footer: "\(title) — \(number)"))
        r.proposedSize = ProposedViewSize(width: page.content.width, height: nil)   // paysage : 842
        return r
    }

    /// PDF avec sommaire (onglet « Plan » de GoodNotes) : une entrée par page, titrée par la 1re ligne.
    static func pdf(title: String, pages: [Page], to url: URL) throws {
        try renderPDF(title: title, pages: pages, to: url)
        guard let doc = PDFDocument(url: url), doc.pageCount == pages.count else { throw CocoaError(.fileReadCorruptFile) }
        let root = PDFOutline()
        for (n, page) in pages.enumerated() {
            guard let pdfPage = doc.page(at: n) else { continue }
            let item = PDFOutline()
            let source = page.content.cover?.title
                ?? ([page.content.text] + page.content.photos.map(\.text)).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                ?? ""
            let firstLine = source.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            item.label = "\(n + 1). " + (firstLine.isEmpty ? "Page \(n + 1)" : String(firstLine.prefix(80)))
            item.destination = PDFDestination(page: pdfPage, at: CGPoint(x: 0, y: pdfPage.bounds(for: .mediaBox).maxY))
            root.insertChild(item, at: root.numberOfChildren)
        }
        doc.outlineRoot = root
        guard doc.write(to: url), PDFDocument(url: url)?.pageCount == pages.count else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func renderPDF(title: String, pages: [Page], to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: PageMetrics.width, height: PageMetrics.minHeight)
        let info = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Sidenotes"] as CFDictionary
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, info) else { throw CocoaError(.fileWriteUnknown) }
        for (n, page) in pages.enumerated() {
            renderer(page, title: title, number: n + 1).render { size, draw in
                var media = CGRect(origin: .zero, size: size)
                let mediaData = withUnsafeBytes(of: &media) { Data($0) }
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: mediaData] as CFDictionary)
                draw(ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
    }

    static func image(_ page: Page, title: String, number: Int) -> UIImage? {
        let r = renderer(page, title: title, number: number)
        r.scale = 2.5
        return r.uiImage
    }
}

/// Page complète et figée : contenu + zones de texte + tracés.
struct PageRenderView: View {
    let page: ExportPage
    var footer: String? = nil

    var body: some View {
        PageContentView(content: page.content)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    ForEach(page.textBoxes) { box in
                        Text(box.text)
                            .font(.system(size: box.fontSize))
                            .foregroundStyle(Color(hex: box.colorHex))
                            .frame(width: box.width, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(6)
                            .rotationEffect(.radians(box.rotation ?? 0))
                            .position(box.center)
                    }
                    if let d = drawingImage(highlights: false) {
                        Image(uiImage: d.image).resizable()
                            .frame(width: d.rect.width, height: d.rect.height)
                            .position(x: d.rect.midX, y: d.rect.midY)
                    }
                    // Surligneurs en mode « produit », comme à l'écran (sur papier sombre : simple transparence, dessous).
                    if let d = drawingImage(highlights: true) {
                        Image(uiImage: d.image).resizable()
                            .frame(width: d.rect.width, height: d.rect.height)
                            .position(x: d.rect.midX, y: d.rect.midY)
                            .blendMode(page.content.tone.isDark ? .normal : .multiply)
                            .zIndex(page.content.tone.isDark ? -1 : 1)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let footer {
                    Text(footer).font(.system(size: 8)).foregroundStyle(.gray).padding(14)
                }
            }
    }

    /// Les tracés sont rendus en mode clair (sinon l'encre noire devient blanche en mode sombre).
    private func drawingImage(highlights: Bool) -> (image: UIImage, rect: CGRect)? {
        let drawing = PKDrawing(strokes: page.drawing.strokes.filter { InkOrder.isHighlight($0) == highlights })
        guard !drawing.strokes.isEmpty else { return nil }
        let rect = drawing.bounds.insetBy(dx: -4, dy: -4)
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: 3)
        }
        return (image: image, rect: rect)
    }
}
