import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Archive .sidenotes

    func archiveData(_ docID: UUID) async throws -> Data {
        guard !failedDocuments.contains(docID), pendingInk[docID]?.isEmpty != false else { throw CocoaError(.fileWriteUnknown) }
        guard let doc = document(docID) else { throw CocoaError(.fileNoSuchFile) }
        let present = Set(doc.slides.map(\.id))
        guard bases[docID]?.meta.pageOrder.allSatisfy({ present.contains($0) }) != false else { throw CocoaError(.fileReadUnknown) }
        return try await archiveData(of: doc)
    }

    func archiveData(of doc: ScanDocument) async throws -> Data {
        guard !newerFormat.contains(doc.id) else { throw CocoaError(.fileReadUnsupportedScheme) }
        guard !hasInkReadIssue(for: doc.id), !hasPendingWrites(for: doc.id) else { throw CocoaError(.fileReadUnknown) }
        let p = paths
        let urls = doc.slides.flatMap { p.files(doc.id, $0).map { ($0.key, $0.value) } }
        // Capture cohérente des empreintes connues avant le travail hors du fil principal.
        let expectedInk = Dictionary(doc.slides.map {
            (p.drawing(doc.id, $0.id).lastPathComponent, inkHashes[$0.id] ?? "")
        }, uniquingKeysWith: { first, _ in first })
        let snapshots = Dictionary(doc.slides.compactMap { slide -> (String, String)? in
            guard let hash = bases[doc.id]?.pages[slide.id]?.inkSnapshotHash else { return nil }
            return (p.drawing(doc.id, slide.id).lastPathComponent, hash)
        }, uniquingKeysWith: { first, _ in first })
        let required = Set(doc.slides.flatMap { slide -> [URL] in
            var files = slide.hasPhoto ? [p.cropped(doc.id, slide.id), p.original(doc.id, slide.id)] : []
            if slide.isPDF { files.append(p.pdfPage(doc.id, slide.id)) }
            if !(inkHashes[slide.id] ?? "").isEmpty || bases[doc.id]?.pages[slide.id]?.inkSnapshotHash != nil {
                files.append(p.drawing(doc.id, slide.id))
            }
            files += slide.blocks.filter { $0.kind == .image }.map { p.blockImage(doc.id, $0.id) }
            files += slide.images.map { p.pageImage(doc.id, $0.id) }
            files += slide.photos.flatMap { p.photoFiles(doc.id, $0) }
            return files
        }.map(\.lastPathComponent))
        return try await Task.detached(priority: .utility) {
            var files: [String: Data] = [:]
            for (name, url) in urls {
                if required.contains(name) || FileManager.default.fileExists(atPath: url.path) || SyncIO.hasDownloadPlaceholder(at: url) {
                    let data: Data
                    if let snapshot = snapshots[name], let expected = expectedInk[name] {
                        data = try InkRevisionStore.committed(mirror: url, legacyHash: expected, snapshotHash: snapshot).bytes
                    } else { data = try Data(contentsOf: url) }
                    if required.contains(name), data.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                    if let expectedHash = expectedInk[name] {
                        _ = try SyncIO.verifiedDrawing(data, expectedHash: expectedHash)
                    }
                    files[name] = data
                }
            }
            guard required.isSubset(of: Set(files.keys)) else { throw CocoaError(.fileReadNoSuchFile) }
            let version = doc.slides.contains { $0.photos.contains { $0.captureMediaID != nil || $0.captureMediaHistory?.isEmpty == false } } ? 3 : 2
            return try JSONEncoder().encode(NotebookArchive(version: version, document: doc, files: files))
        }.value
    }

}
