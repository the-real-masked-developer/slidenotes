import XCTest
import UIKit
import CoreGraphics
@testable import Sidenotes

final class Swift6MigrationTests: XCTestCase {
    @MainActor
    func testM03PDFPresentationAndExportLoadersPreserveGeometry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(root: directory)
        let date = Date()
        var slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full,
                          enhance: false, text: "Test PDF", ocrText: "", createdAt: date, version: 0)
        slide.pdfAspect = 2
        let doc = ScanDocument(id: UUID(), title: "Test", createdAt: date, updatedAt: date, slides: [slide])
        try FileManager.default.createDirectory(at: paths.folder(doc.id), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = paths.pdfPage(doc.id, slide.id)
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 240)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(x: 10, y: 20, width: 30, height: 40))
        }
        try data.write(to: url)
        let document = try XCTUnwrap(PDFPageCache.document(url))
        XCTAssertTrue(document === PDFPageCache.document(url))
        let displayed = paths.content(slide, in: doc, loadPDF: PDFPageCache.page) { _ in nil }
        let exported = await Self.readForExport(paths, slide: slide, doc: doc)
        XCTAssertEqual(displayed.pdfPage?.getBoxRect(.mediaBox), bounds)
        XCTAssertEqual(exported.pdfPage?.getBoxRect(.mediaBox), bounds)
        XCTAssertEqual(displayed.text, exported.text)
        XCTAssertEqual(displayed.minHeight, exported.minHeight)
        XCTAssertEqual(try Data(contentsOf: url), data, "Les sources restent intactes")
        XCTAssertNil(PDFPageCache.uncachedPage(directory.appendingPathComponent("missing.pdf")))
    }

    // Reproduit la frontière d'isolation de l'export, sans Sendable forcé.
    @concurrent nonisolated private static func readForExport(
        _ paths: LibraryPaths, slide: Slide, doc: ScanDocument
    ) async -> sending PageContent {
        paths.content(slide, in: doc) { _ in nil }
    }

    func testM03ConcurrentCaptionMeasurementsRemainStable() async {
        let samples = await withTaskGroup(of: CGFloat.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    var photo = SlidePhoto(origin: .zero, width: 180, aspect: 1.5)
                    photo.text = String(repeating: "Texte de la diapo ", count: 40)
                    return photo.autoSize
                }
            }
            var values: [CGFloat] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(samples.count, 32)
        XCTAssertEqual(Set(samples).count, 1)
        XCTAssertTrue(samples.allSatisfy { $0.isFinite && $0 > 0 })
    }
}
