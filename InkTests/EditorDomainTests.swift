import XCTest
import UIKit
import SwiftUI
@testable import Sidenotes

final class EditorDomainTests: XCTestCase {
    @MainActor
    func testRG139LectureContentMatchesPageGeometry() {
        for landscape in [false, true] {
            for ratio in LectureTemplate.ratios {
                for count in 1...4 {
                    var lecture = LectureTemplate()
                    lecture.landscape = landscape
                    lecture.ratio = ratio
                    lecture.count = count
                    let size = lecture.pageSize
                    var content = PageContent(cropped: nil, text: "", blocks: [], blockImages: [:])
                    content.width = size.width
                    content.minHeight = size.height
                    content.lecture = lecture
                    content.photos = lecture.frames.slots.enumerated().map { index, rect in
                        var photo = SlidePhoto(origin: rect.origin, width: rect.width, aspect: 0.75)
                        photo.slot = index
                        photo.showText = false
                        photo.showNotes = false
                        photo.alignInLectureFrame(rect)
                        return photo
                    }
                    let host = UIHostingController(rootView: PageContentView(content: content))
                    let measured = host.sizeThatFits(in: CGSize(width: size.width, height: .greatestFiniteMagnitude))
                    XCTAssertEqual(measured.height, size.height, accuracy: 0.5,
                                   "Cours \(count) × \(ratio), paysage \(landscape)")
                    let extended = size.height + 70
                    let editor = UIHostingController(rootView: PageContentView(content: content, editorHeight: extended))
                    XCTAssertEqual(editor.sizeThatFits(in: CGSize(width: size.width, height: extended)).height,
                                   extended, accuracy: 0.5)
                }
            }
        }
    }

    @MainActor
    func testRG119PaperChangePreservesOtherPagesAndFutureDefault() {
        let date = Date(timeIntervalSince1970: 1)
        func page(paper: String? = nil, cover: Bool = false) -> Slide {
            Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full,
                  enhance: false, text: "", ocrText: "", createdAt: date, version: 0,
                  paper: paper, isCover: cover)
        }
        let pages = [page(cover: true), page(), page(paper: PaperStyle.lined.rawValue),
                     page(paper: PaperStyle.grid.rawValue)]
        var doc = ScanDocument(id: UUID(), title: "Test", createdAt: date, updatedAt: date,
                               slides: pages, defaultPaper: PaperStyle.lined.rawValue)
        XCTAssertTrue(doc.changePagePaper(.keyboard, tone: nil, pageID: pages[2].id,
                                          rememberForNewPages: true))
        XCTAssertEqual(doc.defaultPaper, PaperStyle.keyboard.rawValue)
        XCTAssertEqual(doc.slides.map(\.id), pages.map(\.id))
        XCTAssertEqual(doc.slides.map(\.isKeyboard), [false, false, true, false])
        XCTAssertEqual(PaperSpec.of(doc.slides[1], in: doc).style, .lined)
        XCTAssertEqual(PaperSpec.of(doc.slides[3], in: doc).style, .grid)
        XCTAssertTrue(doc.changePagePaper(.grid, tone: nil, pageID: pages[3].id,
                                          rememberForNewPages: true))
        XCTAssertTrue(doc.slides[2].isKeyboard)
        XCTAssertEqual(PaperSpec.of(doc.slides[1], in: doc).style, .lined)
        XCTAssertFalse(doc.changePagePaper(.keyboard, tone: nil, pageID: UUID(),
                                           rememberForNewPages: true))
        var reordered = doc
        reordered.slides.swapAt(1, 2)
        reordered.updatedAt = date.addingTimeInterval(1)
        XCTAssertTrue(doc.differsOnlyByPageOrder(from: reordered))
        reordered.slides[1].text = "Changed"
        XCTAssertFalse(doc.differsOnlyByPageOrder(from: reordered))
    }

    func testRG120KeyboardPageRestoresPreviousTool() {
        for original in EditorTool.allCases {
            var state = KeyboardPageToolState()
            XCTAssertNil(state.transition(isKeyboard: false, tool: original))
            XCTAssertEqual(state.transition(isKeyboard: true, tool: original), .text)
            XCTAssertNil(state.transition(isKeyboard: true, tool: .text))
            XCTAssertEqual(state.transition(isKeyboard: false, tool: .text), original)
            XCTAssertNil(state.transition(isKeyboard: false, tool: original))
            XCTAssertNil(state.returnTool)
        }
    }

    @MainActor
    func testRG121ReorderThirdPageWhileFourthIsActive() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let order = [a, b, c, d]
        let layout = EditorLayoutController(gap: 28, minimumSize: CGSize(width: 100, height: 150))
        layout.replaceOrder(order)
        layout.scroll(to: 3)
        let next = ReorderMath.movingIDs(order, selected: [c], target: b, after: false)
        XCTAssertEqual(next, [a, c, b, d])
        layout.replaceOrder(next)
        XCTAssertEqual(layout.pageIDs[layout.currentPage], d)
        XCTAssertEqual(layout.scrollRequest?.page, d)
        layout.replaceOrder([d, a, c, b])
        XCTAssertEqual(layout.currentPage, 0)
        XCTAssertEqual(layout.pageIDs[layout.currentPage], d)
        XCTAssertEqual(layout.scrollRequest?.page, d)
        XCTAssertEqual(layout.scrollRequest?.index, 0)
    }

    func testRG122ViewportUsesFixedToolbarBottomAtZoom() {
        let geometry = NotebookLayoutGeometry(widths: [100, 100, 100], heights: [150, 150, 150],
                                               horizontal: false, gap: 28, minimumSize: CGSize(width: 100, height: 150))
        let offset = CGPoint(x: 0, y: 60)
        let viewport = CGSize(width: 120, height: 200)
        let full = PageLayoutIndex.viewportCenter(offset: offset, viewport: viewport, occludedTop: 0, zoom: 0.5)
        let usable = PageLayoutIndex.viewportCenter(offset: offset, viewport: viewport, occludedTop: 40, zoom: 0.5)
        XCTAssertEqual(geometry.page(at: full), 1)
        XCTAssertEqual(geometry.page(at: usable), 2)
        XCTAssertEqual(usable.y - full.y, 40)
        XCTAssertEqual(usable.x, full.x)
    }

    @MainActor
    func testRG85HistoryControllerOwnsUndoRedo() {
        let history = EditorHistoryController(initial: 0)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        let initialRevision = history.revision
        XCTAssertNil(history.undo())
        XCTAssertEqual(history.revision, initialRevision)
        history.record(1)
        history.record(2)
        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.undo(), 1)
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(history.redo(), 2)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.undo(), 1)
        history.record(3)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.current, 3)
        history.reset(to: 9)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.current, 9)
    }

    @MainActor
    func testRG85LayoutControllerOwnsOrderAndNavigation() {
        let layout = EditorLayoutController(gap: 28, minimumSize: CGSize(width: 100, height: 150))
        let a = UUID(), b = UUID(), c = UUID()
        layout.replaceOrder([a, b, c])
        XCTAssertEqual(layout.index(of: b), 1)
        XCTAssertTrue(layout.rebuild(widths: [100, 100, 100], heights: [150, 150, 150], horizontal: false))
        XCTAssertFalse(layout.rebuild(widths: [100, 100, 100], heights: [150, 150, 150], horizontal: false))
        XCTAssertEqual(layout.visibleIndices(in: CGRect(x: 0, y: 0, width: 100, height: 50), pinned: [c, c]), [0, 2])
        layout.scroll(to: 2)
        XCTAssertEqual(layout.currentPage, 2)
        XCTAssertEqual(layout.scrollRequest?.index, 2)
        let token = layout.scrollRequest?.token
        layout.scroll(to: 99)
        XCTAssertEqual(layout.scrollRequest?.token, token)
        layout.replaceOrder([b, a])
        XCTAssertNil(layout.index(of: c))
        XCTAssertEqual(layout.index(of: b), 0)
        XCTAssertTrue(layout.rebuild(widths: [100, 100], heights: [150, 150], horizontal: true))
        layout.clampCurrentPage()
        XCTAssertEqual(layout.currentPage, 1)
        layout.updateCurrentPage(center: .zero)
        XCTAssertEqual(layout.currentPage, 0)
    }

    @MainActor
    func testRG85MediaCacheRevisionsStayPageLocal() {
        let cache = EditorMediaCache()
        let a = UUID(), b = UUID()
        let initialA = cache.revision(for: a)
        let initialB = cache.revision(for: b)
        cache.invalidate(a)
        XCTAssertNotEqual(cache.revision(for: a), initialA)
        XCTAssertEqual(cache.revision(for: b), initialB)
        cache.invalidateAll()
        XCTAssertNotEqual(cache.revision(for: b), initialB)
    }

    @MainActor
    func testRG85ToolPreferencesMigrateAndWriteOnlyChangedKeys() throws {
        let suite = "Sidenotes.EditorDomainTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = ["ballpoint": [0.6, 1.2, 2.2, 4.0, 6.0]]
        defaults.set(legacy, forKey: "tool.gpenWidths")
        defaults.set(true, forKey: "tool.widths5")
        defaults.set(true, forKey: "tool.widthScale59")
        defaults.set(2, forKey: "tool.penWidthIndex")
        let first = EditorToolPreferences(defaults: defaults)
        XCTAssertEqual(first.gpenWidths["ballpoint"]?.count, 4)
        XCTAssertEqual(defaults.dictionary(forKey: "tool.backup5.gpenWidths") as? [String: [Double]], legacy)
        XCTAssertTrue(defaults.bool(forKey: "tool.widths4"))
        XCTAssertEqual(defaults.string(forKey: "tool.penEngineChoice"), PenEngineChoice.gpenT.rawValue)
        let second = EditorToolPreferences(defaults: defaults)
        first.penWidthIndex = 3
        second.highlighterOpacity = 0.6
        XCTAssertEqual(defaults.integer(forKey: "tool.penWidthIndex"), 3)
        XCTAssertEqual(defaults.double(forKey: "tool.hlOpacity"), 0.6, accuracy: 0.0001)
        let reopened = EditorToolPreferences(defaults: defaults)
        XCTAssertEqual(reopened.penWidthIndex, 3)
        XCTAssertEqual(reopened.highlighterOpacity, 0.6, accuracy: 0.0001)
        XCTAssertEqual(reopened.gpenWidths["ballpoint"], first.gpenWidths["ballpoint"])
    }
}
