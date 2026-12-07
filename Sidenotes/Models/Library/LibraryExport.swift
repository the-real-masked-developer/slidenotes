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

    /// Unlike preview rendering, a native export must not silently skip missing
    /// media or unreadable drawings. All source files stay untouched.
    private func renderGoodnotesPages(_ doc: ScanDocument) async throws -> [ExportPage] {
        let p = paths
        let refs = inkExportReferences(doc)
        return try await Task.detached(priority: .userInitiated) {
            try doc.slides.map { slide in
                let drawing = try Self.exportDrawing(at: p.drawing(doc.id, slide.id), reference: refs[slide.id])
                let content = p.content(slide, in: doc) { UIImage(contentsOfFile: $0.path) }
                guard (!slide.hasPhoto || content.cropped != nil),
                      (!slide.isPDF || content.pdfPage != nil),
                      slide.images.allSatisfy({ content.imageFiles[$0.id] != nil }),
                      slide.photos.allSatisfy({ content.photoFiles[$0.id] != nil }),
                      slide.blocks.filter({ $0.kind == .image }).allSatisfy({ content.blockImages[$0.id] != nil })
                else { throw GoodnotesArchive.Failure.invalidObject }
                return ExportPage(content: content, textBoxes: slide.textBoxes, drawing: drawing)
            }
        }.value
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
        let p = paths
        let refs = inkExportReferences(doc)
        return try await Task.detached(priority: .userInitiated) {
            try doc.slides.map { slide in
                let drawing = try Self.exportDrawing(at: p.drawing(doc.id, slide.id), reference: refs[slide.id])
                let content = p.content(slide, in: doc) { UIImage(contentsOfFile: $0.path) }
                return ExportPage(content: content, textBoxes: slide.textBoxes, drawing: drawing)
            }
        }.value
    }

}
