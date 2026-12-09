import XCTest
import UIKit
@testable import Sidenotes

final class LectureAINotesTests: XCTestCase {
    @MainActor
    func testRG137cOutsideTapTransitionsOneStepAtATime() {
        XCTAssertEqual(LectureAIOutsideTap.action(visible: true, filtered: true), .showAll)
        XCTAssertEqual(LectureAIOutsideTap.action(visible: true, filtered: false), .close)
        XCTAssertEqual(LectureAIOutsideTap.action(visible: false, filtered: true), .none)
        XCTAssertEqual(LectureAIOutsideTap.action(visible: false, filtered: false), .none)
    }

    @MainActor
    func testRG137TranscriptionPreservesOCRAndOldNotebook() throws {
        var photo = SlidePhoto(origin: .zero, width: 100, aspect: 1.5)
        photo.text = "Texte édité"
        photo.ocrText = "OCR original"
        let old = try JSONDecoder().decode(SlidePhoto.self, from: JSONEncoder().encode(photo))
        XCTAssertNil(old.aiTranscription)
        let response = #"{"transcription":"Exact English text\nNa+ / K+","correction":null}"#
        photo.aiTranscription = SideNotes.parseTranscription(response)
        XCTAssertEqual(photo.aiTranscription, "Exact English text\nNa+ / K+")
        XCTAssertTrue(SideNotes.explicitlyNoCorrection(response))
        XCTAssertNil(SideNotes.parseTranscription(#"{"transcription":null}"#))
        XCTAssertEqual(try JSONDecoder().decode(SlidePhoto.self, from: JSONEncoder().encode(photo)), photo)
        XCTAssertEqual(photo.text, old.text)
        XCTAssertEqual(photo.ocrText, old.ocrText)
    }

    @MainActor
    func testRG137CategoryCompilationKeepsAllTextAndOrder() throws {
        var first = SlidePhoto(origin: .zero, width: 100, aspect: 1)
        first.slot = 0
        first.aiTranscription = "Full original text 👩‍🔬"
        first.notes = [SideNote(kind: .reexplain, text: "Essentiel", details: "Détail intégral"),
                       SideNote(kind: .schema, text: "Schéma", details: "Flèche A → B")]
        var second = SlidePhoto(origin: .zero, width: 100, aspect: 1)
        second.slot = 1
        second.aiTranscription = String(repeating: "Révision complète – αβ 🐾\n", count: 300)
        XCTAssertEqual(LectureAIEntry.ordered([second, first]).map(\.id), [first.id, second.id])
        let page = UUID()
        let entries = [LectureAIEntry(pageID: page, pageNumber: 1, slideNumber: 1, photo: first),
                       LectureAIEntry(pageID: page, pageNumber: 1, slideNumber: 2, photo: second)]
        let sections = LectureAICompilation.sections(entries: entries, categories: [.transcription, .explanation])
        XCTAssertTrue(sections[0].contains("Détail intégral"))
        XCTAssertTrue(sections[0].contains("Flèche A → B"))
        XCTAssertTrue(sections[1].contains("[Contenu non généré]"))
        XCTAssertFalse(sections.joined().contains("Correction"))
        let pages = try XCTUnwrap(LectureAICompilation.paginate(sections, style: RichText.defaultStyle,
                                                              size: CGSize(width: 240, height: 220)))
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.map { RichText.plainText($0) }.joined(), sections.joined())
    }

    @MainActor
    func testRG137TargetedScrollDoesNotAlterPageOrder() {
        let layout = EditorLayoutController(gap: 28, minimumSize: CGSize(width: 100, height: 100))
        let pages = [UUID(), UUID()]
        layout.replaceOrder(pages)
        let rect = CGRect(x: 10, y: 30, width: 40, height: 20)
        layout.scroll(to: 1, target: rect)
        XCTAssertEqual(layout.scrollRequest?.page, pages[1])
        XCTAssertEqual(layout.scrollTarget, rect)
        XCTAssertEqual(layout.pageIDs, pages)
        layout.scroll(to: 0)
        XCTAssertNil(layout.scrollTarget)
    }
}
