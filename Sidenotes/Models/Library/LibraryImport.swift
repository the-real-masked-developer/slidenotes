import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Import

    @discardableResult
    // MARK: Import PDF

    /// Découpe un PDF page par page : chaque page devient une page du carnet (fichier PDF d'une page, net à tous les zooms).
    /// Pages d'un PDF → pages du carnet. Tout le travail lourd se fait hors du fil principal (voir `PDFImporter`).
    private func pdfSlides(from url: URL, docID: UUID,
                           progress: @escaping @Sendable (PDFImporter.Step) -> Void) async throws -> [Slide] {
        let tmp = try PDFImporter.temporaryCopy(of: url)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let paths = self.paths
        try FileManager.default.createDirectory(at: paths.folder(docID), withIntermediateDirectories: true)
        let pages = try await PDFImporter.extract(tmp, destination: { paths.pdfPage(docID, $0) }, progress: progress)
        return pages.map { p in
            var slide = Slide(id: p.id, hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                              text: "", ocrText: p.text, createdAt: .now, version: 0,
                              paper: PaperStyle.blank.rawValue)
            slide.landscape = p.size.width > p.size.height ? true : nil
            slide.pdfAspect = p.size.height / p.size.width
            return slide
        }
    }

    /// Nouveau carnet à partir d'un PDF (couverture en option).
    func importPDF(from url: URL, title: String, cover: Bool, coverHex: String, folderID: UUID?,
                   progress: @escaping @Sendable (PDFImporter.Step) -> Void = { _ in }) async throws -> UUID {
        let id = UUID()
        let slides = try await pdfSlides(from: url, docID: id, progress: progress)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var doc = ScanDocument(id: id, title: t.isEmpty ? url.deletingPathExtension().lastPathComponent : t,
                               createdAt: .now, updatedAt: .now, slides: [], coverHex: coverHex, folderID: folderID,
                               defaultPaper: PaperStyle.defaultStyle.rawValue, defaultTone: PaperTone.defaultTone.rawValue)
        doc.pressureCurve = PressureCurve.storedDefault.values
        if cover {
            doc.slides.append(Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                                    text: "", ocrText: "", createdAt: .now, version: 0, isCover: true))
        }
        doc.slides += slides
        documents.append(doc)
        persist(documents.count - 1)
        return id
    }

    /// Ajoute les pages d'un PDF dans un carnet, à la suite de la page indiquée.
    @discardableResult
    func insertPDF(from url: URL, into docID: UUID, after: UUID?,
                   progress: @escaping @Sendable (PDFImporter.Step) -> Void = { _ in }) async throws -> [UUID] {
        guard index(docID) != nil else { return [] }
        let slides = try await pdfSlides(from: url, docID: docID, progress: progress)
        guard let i = index(docID) else { return [] }            // (le carnet a pu changer pendant l'import)
        let at = insertionIndex(i, after: after)
        documents[i].slides.insert(contentsOf: slides, at: at)
        persist(i)
        return slides.map(\.id)
    }

    func importNotebook(from url: URL) throws -> UUID {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let archive = try JSONDecoder().decode(NotebookArchive.self, from: data)
        guard archive.format == "sidenotes-notebook", [1, 2, 3].contains(archive.version),
              Set(archive.document.slides.map(\.id)).count == archive.document.slides.count,
              archive.files.keys.allSatisfy({ !$0.isEmpty && !$0.contains("/") && !$0.contains("..") }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var doc = archive.document
        doc.slides = doc.slides.map { $0.aligningLecturePhotos() }
        for slide in doc.slides {
            guard slide.pdfAspect.map({ $0.isFinite && $0 > 0 }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
            // Un client ancien refuse l'archive v3 plutôt que perdre une révision.
            if archive.version < 3, slide.photos.contains(where: { $0.captureMediaID != nil || $0.captureMediaHistory?.isEmpty == false }) { throw CocoaError(.fileReadCorruptFile) }
            for photo in slide.photos where photo.captureMediaID != nil || photo.captureMediaHistory?.isEmpty == false {
                guard paths.photoFiles(doc.id, photo).allSatisfy({ archive.files[$0.lastPathComponent]?.isEmpty == false }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            let required = paths.files(doc.id, slide).keys.filter { name in
                if name.hasSuffix("-drawing.pk") || name.hasSuffix("-original") { return false }
                if name == paths.cropped(doc.id, slide.id).lastPathComponent { return slide.hasPhoto }
                return true
            }
            guard required.allSatisfy({ archive.files[$0]?.isEmpty == false }) else { throw CocoaError(.fileReadCorruptFile) }
        }
        if index(doc.id) != nil || FileManager.default.fileExists(atPath: folder(doc.id).path) { doc.id = UUID() }   // déjà présent → on importe une copie
        doc.deletedAt = nil
        if let f = doc.folderID, folder(id: f) == nil { doc.folderID = nil }
        let dir = folder(doc.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, fileData) in archive.files where !name.contains("/") && !name.contains("..") {
            try fileData.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        documents.append(doc)
        persist(documents.count - 1)
        return doc.id
    }
}
