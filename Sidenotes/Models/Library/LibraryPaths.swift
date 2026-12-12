import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

/// Chemins des fichiers (utilisables hors du fil principal).
struct LibraryPaths: Sendable {
    let root: URL
    func folder(_ docID: UUID) -> URL { root.appendingPathComponent(docID.uuidString, isDirectory: true) }
    func original(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-original") }
    func cropped(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-slide.jpg") }
    func drawing(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-drawing.pk") }
    func blockImage(_ d: UUID, _ b: UUID) -> URL { folder(d).appendingPathComponent("\(b.uuidString)-block.jpg") }
    func pageImage(_ d: UUID, _ i: UUID) -> URL { folder(d).appendingPathComponent("\(i.uuidString)-img.jpg") }
    func photoOriginal(_ d: UUID, _ p: UUID) -> URL { folder(d).appendingPathComponent("\(p.uuidString)-photo-original") }
    func photoCropped(_ d: UUID, _ p: UUID) -> URL { folder(d).appendingPathComponent("\(p.uuidString)-photo.jpg") }
    func pdfPage(_ d: UUID, _ s: UUID) -> URL { folder(d).appendingPathComponent("\(s.uuidString)-page.pdf") }

    func photoFiles(_ d: UUID, _ photo: SlidePhoto) -> [URL] {
        photo.retainedMediaIDs.flatMap { [photoOriginal(d, $0), photoCropped(d, $0)] }
    }

    /// Tous les fichiers d'une page, indexés par leur nom.
    func files(_ d: UUID, _ slide: Slide) -> [String: URL] {
        var urls = [original(d, slide.id), cropped(d, slide.id), drawing(d, slide.id)]
        if slide.isPDF { urls.append(pdfPage(d, slide.id)) }
        urls += slide.blocks.filter { $0.kind == .image }.map { blockImage(d, $0.id) }
        urls += slide.images.map { pageImage(d, $0.id) }
        urls += slide.photos.flatMap { photoFiles(d, $0) }
        return Dictionary(urls.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Contenu affichable d'une page. `load` permet de mettre les images en cache.
    func content(_ slide: Slide, in doc: ScanDocument,
                 loadPDF: (URL) -> CGPDFPage? = PDFPageCache.uncachedPage,
                 load: (URL) -> UIImage?) -> PageContent {
        let paper = PaperSpec.of(slide, in: doc)
        var blockImages: [UUID: UIImage] = [:]
        for b in slide.blocks where b.kind == .image { blockImages[b.id] = load(blockImage(doc.id, b.id)) }
        var imageFiles: [UUID: UIImage] = [:]
        for img in slide.images { imageFiles[img.id] = load(pageImage(doc.id, img.id)) }
        var photoFiles: [UUID: UIImage] = [:]
        for ph in slide.photos { photoFiles[ph.id] = load(photoCropped(doc.id, ph.mediaID)) }
        var c = PageContent(cropped: slide.hasPhoto ? load(cropped(doc.id, slide.id)) : nil,
                           text: slide.text, blocks: slide.blocks, blockImages: blockImages,
                           paper: paper.style, tone: paper.tone,
                           cover: slide.isCover ? CoverInfo(title: doc.title, colorHex: doc.coverHex ?? "#5856D6",
                                                            date: doc.createdAt) : nil,
                           images: slide.images, imageFiles: imageFiles,
                           photos: slide.photos, photoFiles: photoFiles)
        c.width = slide.pageWidth
        c.minHeight = slide.pageMinHeight
        c.richText = slide.isKeyboard ? RichText.decode(slide.richText) : nil
        c.keyboardMargin = RichText.pageMargin(slide.keyboardMargin)
        c.cover?.font = doc.coverFont
        c.cover?.style = doc.coverStyle
        c.cover?.label = doc.coverLabel
        if slide.isPDF { c.pdfPage = loadPDF(pdfPage(doc.id, slide.id)) }
        c.tables = slide.tables ?? []
        c.lecture = slide.lecture
        c.lectureNoteAppearance = doc.lectureNoteAppearance
        c.lectureNoteOverrides = slide.lectureNoteOverrides ?? [:]
        return c
    }
}
