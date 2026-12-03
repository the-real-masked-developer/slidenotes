import UIKit
import PDFKit

/// Import de PDF, entièrement hors du fil principal : l'interface reste fluide même pour un PDF de plusieurs
/// centaines de pages, et l'app n'est jamais coupée par iOS pour « ne répond plus ».
///
/// Pour chaque page :
/// 1. copie **vectorielle** dans son propre fichier (CoreGraphics), remise à l'endroit (pages pivotées comprises) ;
/// 2. si une page résiste (PDF abîmé, format exotique), copie **en image** haute définition : aucune page n'est perdue ;
/// 3. lecture du **texte** de la page ; si le PDF est scanné (pas de texte dedans), **lecture du texte de l'image**
///    (reconnaissance de texte de l'iPad) pour que la recherche, les flashcards et l'IA fonctionnent.
enum PDFImporter {
    struct Page: Sendable {
        let id: UUID
        let size: CGSize          // taille de la page, à l'endroit
        let text: String
    }

    enum Step: Sendable { case copying(Int, Int), reading(Int, Int) }

    enum Failure: LocalizedError {
        case unreadable, locked, empty
        var errorDescription: String? {
            switch self {
            case .unreadable: return "Ce fichier n'a pas pu être ouvert comme un PDF."
            case .locked: return "Ce PDF est protégé par un mot de passe : déverrouille-le d'abord (par exemple dans Fichiers)."
            case .empty: return "Ce PDF ne contient aucune page."
            }
        }
    }

    /// Copie le PDF choisi dans un fichier temporaire (l'accès au fichier choisi ne dure pas).
    static func temporaryCopy(of url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        var coordError: NSError?
        var copyError: Error?
        // Coordination : un PDF d'iCloud Drive pas encore téléchargé est d'abord rapatrié.
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { readable in
            do { try FileManager.default.copyItem(at: readable, to: tmp) } catch { copyError = error }
        }
        if let e = coordError { throw e }
        if let e = copyError { throw e }
        return tmp
    }

    /// Nombre de pages (lecture rapide), ou erreur claire.
    static func pageCount(_ url: URL) throws -> Int {
        guard let doc = CGPDFDocument(url as CFURL) else { throw Failure.unreadable }
        if doc.isEncrypted && !doc.isUnlocked { throw Failure.locked }
        guard doc.numberOfPages > 0 else { throw Failure.empty }
        return doc.numberOfPages
    }

    /// Découpe le PDF en pages (fichiers `destination(id)`), hors du fil principal.
    static func extract(_ url: URL, destination: @escaping @Sendable (UUID) -> URL,
                        progress: @escaping @Sendable (Step) -> Void) async throws -> [Page] {
        try await Task.detached(priority: .userInitiated) {
            guard let doc = CGPDFDocument(url as CFURL) else { throw Failure.unreadable }
            if doc.isEncrypted && !doc.isUnlocked && !doc.unlockWithPassword("") { throw Failure.locked }
            let count = doc.numberOfPages
            guard count > 0 else { throw Failure.empty }
            let kit = PDFDocument(url: url)            // pour le texte intégré
            var pages: [Page] = []
            var written: [URL] = []
            do {
                for n in 1...count {
                    try Task.checkCancellation()
                    progress(.copying(n, count))
                    let id = UUID()
                    let file = destination(id)
                    var size: CGSize?
                    var text = ""
                    autoreleasepool {
                        if let page = doc.page(at: n) {
                            size = writeVector(page, to: file) ?? writeImage(page, to: file)
                        }
                        text = kit?.page(at: n - 1)?.string ?? ""
                    }
                    guard let size else { throw Failure.unreadable }
                    written.append(file)
                    pages.append(Page(id: id, size: size, text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                // PDF scanné : aucune page n'a de texte (ou presque) → lecture du texte des images.
                let withText = pages.filter { $0.text.count > 20 }.count
                if withText * 4 < pages.count {
                    for (k, p) in pages.enumerated() where p.text.count <= 20 {
                        try Task.checkCancellation()
                        progress(.reading(k + 1, pages.count))
                        guard let page = CGPDFDocument(destination(p.id) as CFURL)?.page(at: 1),
                              let image = render(page, longSide: 2200) else { continue }
                        let read = await TextRecognizer.recognize(image)
                        pages[k] = Page(id: p.id, size: p.size, text: read)
                    }
                }
            } catch {
                for f in written { try? FileManager.default.removeItem(at: f) }
                throw error
            }
            return pages
        }.value
    }

    /// Taille de la page à l'endroit (rotation du PDF appliquée).
    private static func uprightSize(_ page: CGPDFPage) -> CGSize? {
        let box = page.getBoxRect(.cropBox)
        let rotated = ((page.rotationAngle % 360) + 360) % 180 != 0
        let size = CGSize(width: rotated ? box.height : box.width, height: rotated ? box.width : box.height)
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return nil }
        return size
    }

    /// Copie vectorielle (texte et dessins restent nets à tous les zooms), page remise à l'endroit.
    private static func writeVector(_ page: CGPDFPage, to url: URL) -> CGSize? {
        guard let size = uprightSize(page) else { return nil }
        var media = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &media, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: media, rotate: 0, preserveAspectRatio: true))
        ctx.clip(to: page.getBoxRect(.cropBox))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
        ctx.endPDFPage()
        ctx.closePDF()
        guard let check = CGPDFDocument(url as CFURL), check.numberOfPages == 1 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return size
    }

    /// Secours : la page en image haute définition, dans un PDF d'une page.
    private static func writeImage(_ page: CGPDFPage, to url: URL) -> CGSize? {
        let size = uprightSize(page) ?? CGSize(width: 595, height: 842)
        guard let image = render(page, longSide: 2400) else { return nil }
        var media = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &media, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: media)
        ctx.endPDFPage()
        ctx.closePDF()
        return size
    }

    /// Image de la page (fond blanc), le plus grand côté à `longSide` pixels.
    static func render(_ page: CGPDFPage, longSide: CGFloat) -> CGImage? {
        guard let size = uprightSize(page) else { return nil }
        let k = longSide / max(size.width, size.height)
        let w = Int(size.width * k), h = Int(size.height * k)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: k, y: k)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}
