import XCTest
import UIKit
@testable import Sidenotes

final class EditorDomainTests: XCTestCase {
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
