import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Export

    private func safeName(_ title: String) -> String {
        title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
    }

    /// Export intégral ou sélection explicite, sans suivi d'envoi.
    func export(_ docID: UUID, as format: ExportFormat, pages: [UUID]? = nil) async throws -> [URL] {
        guard var doc = document(docID) else { throw CocoaError(.fileNoSuchFile) }
        if let pages {
            let selected = Set(pages)
            doc.slides = doc.slides.filter { selected.contains($0.id) }
        }
        guard !doc.slides.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        guard !hasPendingWrites(for: docID), !hasInkReadIssue(for: docID) else { throw CocoaError(.fileReadUnknown) }
        return try await exportFiles(doc, as: format)
    }

    private func exportFiles(_ doc: ScanDocument, as format: ExportFormat) async throws -> [URL] {
        let fm = FileManager.default
        let dir = exportsURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = safeName(doc.title)

        switch format {
        case .native:
            let url = dir.appendingPathComponent("\(name).sidenotes")
            try await archiveData(of: doc).write(to: url, options: .atomic)
            return [url]

        case .pdf:
            let url = dir.appendingPathComponent("\(name).pdf")
            let pages = try await renderPages(doc)
            try PageExporter.pdf(title: doc.title, pages: pages, to: url)
            return [url]

        case .goodnotes:
            guard !failedDocuments.contains(doc.id) else { throw CocoaError(.fileWriteUnknown) }
            let url = dir.appendingPathComponent("\(name).goodnotes")
            let pages = try await renderGoodnotesPages(doc)
            try await GoodnotesExporter.export(title: doc.title, pages: pages, to: url)
            return [url]

        case .png:
            let pages = try await renderPages(doc)
            var urls: [URL] = []
            for (n, page) in pages.enumerated() {
                guard let png = PageExporter.image(page, title: doc.title, number: n + 1)?.pngData() else { throw CocoaError(.fileWriteUnknown) }
                let url = dir.appendingPathComponent(String(format: "%@ - page %02d.png", name, n + 1))
                try png.write(to: url, options: .atomic)
                urls.append(url)
            }
            return urls
        }
    }

    /// Le rendu exporté est construit hors MainActor à partir d'une copie
    /// des métadonnées et de fichiers propres à cet export. Le résultat
    /// non-Sendable est transféré à l'acteur UI, sans propriétaire concurrent.
    private func renderGoodnotesPages(_ doc: ScanDocument) async throws -> [ExportPage] {
        try await Self.buildExportPages(doc, paths: paths, references: inkExportReferences(doc), strictMedia: true)
    }

    private struct InkExportReference: Sendable { let legacy: String; let snapshot: String? }

    private func inkExportReferences(_ doc: ScanDocument) -> [UUID: InkExportReference] {
        Dictionary(doc.slides.map { slide in
            (slide.id, InkExportReference(legacy: inkHashes[slide.id] ?? "",
                                          snapshot: bases[doc.id]?.pages[slide.id]?.inkSnapshotHash))
        }, uniquingKeysWith: { first, _ in first })
    }

    nonisolated private static func exportDrawing(at url: URL, reference: InkExportReference?) throws -> PKDrawing {
        switch SyncIO.readInk(at: url, expectedHash: reference?.legacy ?? "", snapshotHash: reference?.snapshot) {
        case .blank: return PKDrawing()
        case .loaded(let drawing): return drawing
        case .unavailable, .corrupt: throw CocoaError(.fileReadCorruptFile)
        }
    }

    private func renderPages(_ doc: ScanDocument) async throws -> [ExportPage] {
        try await Self.buildExportPages(doc, paths: paths, references: inkExportReferences(doc), strictMedia: false)
    }

    /// Une seule implémentation du chargement, en conservant les contrôles
    /// Goodnotes. Aucun cache UIKit/PDF de présentation n'est capturé.
    @concurrent nonisolated private static func buildExportPages(
        _ doc: ScanDocument, paths: LibraryPaths,
        references: [UUID: InkExportReference], strictMedia: Bool
    ) async throws -> sending [ExportPage] {
        var result: [ExportPage] = []
        result.reserveCapacity(doc.slides.count)
        for slide in doc.slides {
            try Task.checkCancellation()
            let drawing = try exportDrawing(at: paths.drawing(doc.id, slide.id), reference: references[slide.id])
            let content = paths.content(slide, in: doc) { UIImage(contentsOfFile: $0.path) }
            if strictMedia {
                guard (!slide.hasPhoto || content.cropped != nil),
                      (!slide.isPDF || content.pdfPage != nil),
                      slide.images.allSatisfy({ content.imageFiles[$0.id] != nil }),
                      slide.photos.allSatisfy({ content.photoFiles[$0.id] != nil }),
                      slide.blocks.filter({ $0.kind == .image }).allSatisfy({ content.blockImages[$0.id] != nil })
                else { throw GoodnotesArchive.Failure.invalidObject }
            }
            result.append(ExportPage(content: content, textBoxes: slide.textBoxes, drawing: drawing))
        }
        try Task.checkCancellation()
        return result
    }

}
