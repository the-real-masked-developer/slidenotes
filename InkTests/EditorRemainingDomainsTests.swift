import XCTest
import UIKit
import PencilKit
@testable import Sidenotes

final class EditorRemainingDomainsTests: XCTestCase {
    @MainActor
    func testRG87InkControllerKeepsPageLocalDrawingAndSelectionSnapshot() {
        let ink = EditorInkController()
        let a = UUID(), b = UUID()
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 10, y: 10), 0, 2), (CGPoint(x: 30, y: 20), 0.1, 2)],
            created: Date())
        ink.record(PKDrawing(strokes: [stroke]), page: a)
        XCTAssertEqual(ink.inkVersion, 1)
        XCTAssertNil(ink.drawings[b])
        XCTAssertEqual(ink.snapshot(including: [stroke], page: b)[b]?.strokes.count, 1)
        XCTAssertNil(ink.drawings[b])
        XCTAssertEqual(ink.drawings[a]?.strokes.count, 1)
        XCTAssertEqual(EditorInkController.fingerprint(ink.drawings[a]!), NotebookEditorModel.inkPrint(ink.drawings[a]!))
    }

    @MainActor
    func testRG87SelectionControllerRotatesAndNotifiesOnlyOnTransitions() {
        let controller = EditorSelectionController()
        var transitions: [Bool] = []
        controller.onObjectDrag = { transitions.append($0) }
        controller.setDragging(true)
        controller.setDragging(true)
        controller.setDragging(false)
        XCTAssertEqual(transitions, [true, false])
        let page = UUID()
        let box = TextBox(text: "Note", center: CGPoint(x: 30, y: 20), width: 60, fontSize: 12, colorHex: "#000000")
        let selection = EditorSelection(pageID: page, strokes: [], boxes: [box], images: [],
                                        bounds: CGRect(x: 0, y: 0, width: 40, height: 40))
        let rotated = EditorSelectionController.rotated(selection, by: .pi / 2)
        XCTAssertEqual(rotated.pageID, page)
        XCTAssertEqual(rotated.boxes[0].center.x, 20, accuracy: 0.001)
        XCTAssertEqual(rotated.boxes[0].center.y, 30, accuracy: 0.001)
        XCTAssertEqual(selection.boxes[0].center.x, 30)
    }

    @MainActor
    func testRG87RichTextControllerRetainsDirtyPagesAndFocusTokens() {
        let text = EditorRichTextController()
        let a = UUID(), b = UUID()
        var loads = 0
        _ = text.text(for: a) { loads += 1; return NSAttributedString(string: "Initial") }
        _ = text.text(for: a) { loads += 1; return NSAttributedString(string: "Wrong") }
        XCTAssertEqual(loads, 1)
        let mutable = NSMutableAttributedString(string: "Edited")
        text.stage(mutable, page: b)
        mutable.mutableString.append(" external mutation")
        text.discardCleanCache()
        XCTAssertNil(text.cachedTexts[a])
        XCTAssertEqual(text.cachedTexts[b]?.string, "Edited")
        XCTAssertEqual(text.dirtyPages, [b])
        XCTAssertTrue(text.encodedChanges(activePages: [a]).isEmpty)
        XCTAssertEqual(text.encodedChanges(activePages: [b]).keys.first, b)
        text.requestFocus(page: b, location: 2)
        let token = text.richFocus?.token
        text.requestFocus(page: b, location: 3)
        XCTAssertNotEqual(text.richFocus?.token, token)
        text.resetPage(b)
        XCTAssertTrue(text.dirtyPages.isEmpty)
        XCTAssertEqual(text.cachedTexts[b]?.length, 0)
    }

    @MainActor
    func testRG87PersistenceConfirmationDoesNotAdvanceOnFailure() {
        let persistence = EditorPersistenceController()
        let page = UUID()
        persistence.record(at: 1)
        let first = persistence.prepare(pages: [page], drawings: [:], boxes: [:], images: [:], photos: [:], selection: nil)
        XCTAssertEqual(first.notes[page]?.inkDirty, true)
        // Simulate failed storage: do not confirm.
        let retry = persistence.prepare(pages: [page], drawings: [:], boxes: [:], images: [:], photos: [:], selection: nil)
        XCTAssertTrue(persistence.isDirty)
        XCTAssertEqual(retry.notes[page]?.inkDirty, true)
        persistence.confirm(retry)
        XCTAssertFalse(persistence.isDirty)
        let saved = persistence.prepare(pages: [page], drawings: [:], boxes: [:], images: [:], photos: [:], selection: nil)
        XCTAssertEqual(saved.notes[page]?.inkDirty, false)
        persistence.invalidateBaseline()
        XCTAssertEqual(persistence.prepare(pages: [page], drawings: [:], boxes: [:], images: [:], photos: [:], selection: nil).notes[page]?.inkDirty, true)
    }

    @MainActor
    func testRG87SyncSkipsRemoteReadsDuringInteraction() {
        let sync = EditorSyncController()
        let now = Date()
        var announces = 0, reads = 0
        XCTAssertEqual(sync.interval(waitingForCapture: false, lowPower: false), 15)
        XCTAssertFalse(sync.poll(now: now, busy: true, announce: { announces += 1 },
                                peers: { ["iPad"] }, hasChanges: { reads += 1; return true }))
        XCTAssertEqual(announces, 1)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(sync.interval(waitingForCapture: false, lowPower: false), 4)
        XCTAssertEqual(sync.interval(waitingForCapture: false, lowPower: true), 30)
        XCTAssertEqual(sync.interval(waitingForCapture: true, lowPower: true), 2)
        XCTAssertTrue(sync.poll(now: now.addingTimeInterval(10), busy: false, announce: { announces += 1 },
                               peers: { ["iPad"] }, hasChanges: { reads += 1; return true }))
        XCTAssertEqual(announces, 1)
        XCTAssertEqual(reads, 1)
        _ = sync.poll(now: now.addingTimeInterval(46), busy: false, announce: { announces += 1 },
                      peers: { [] }, hasChanges: { false })
        XCTAssertEqual(announces, 2)
        XCTAssertTrue(sync.othersEditing.isEmpty)
    }

    @MainActor
    func testRG87CaptureReservationsAndDuplicateAIRequests() async {
        let capture = EditorCaptureController()
        let a = UUID(), b = UUID()
        capture.reserve(page: a, slot: 1)
        capture.reserve(page: b, slot: 1)
        capture.release(page: a, slot: 1)
        XCTAssertNil(capture.reservedSlots[a])
        XCTAssertEqual(capture.reservedSlots[b], [1])
        XCTAssertTrue(capture.beginChat(page: a))
        XCTAssertFalse(capture.beginChat(page: a))
        XCTAssertTrue(capture.beginChat(page: b))
        capture.finishChat(page: a)
        XCTAssertTrue(capture.beginChat(page: a))
        let bad = await EditorCaptureController.prepare(data: Data(), enhance: false)
        XCTAssertNil(bad)
    }
}
