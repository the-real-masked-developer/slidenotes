import XCTest
import UIKit
import PencilKit
import Observation
@testable import Sidenotes

final class EditorPerformanceTests: XCTestCase {
    @MainActor
    func testRG96StorageWorkerRunsOffMainAndPropagatesFailures() async throws {
        let onMain = try await StorageIOWorker.perform { Thread.isMainThread }
        XCTAssertFalse(onMain)
        let value = try await StorageIOWorker.perform { Data([1, 2, 3]) }
        XCTAssertEqual(value, Data([1, 2, 3]))
        do {
            let _: Int = try await StorageIOWorker.perform { throw CocoaError(.fileWriteOutOfSpace) }
            XCTFail("Une panne ne doit pas être confirmée")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace) }
    }

    @MainActor
    func testRG96RemoteProbeConservativelyReconcilesMissingDirectory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let probe = try await StorageIOWorker.probe(notebook: dir, seen: [:], inspectPages: true)
        XCTAssertTrue(probe.requiresReconciliation)
        XCTAssertTrue(probe.peers.isEmpty)
    }

    func testRG95InterruptedPairRecoversAndRejectsConcurrentBytes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ink = dir.appendingPathComponent("ink")
        let page = dir.appendingPathComponent("page")
        let journal = dir.appendingPathComponent("journal")
        let oldInk = Data([1]), oldPage = Data([2]), newInk = Data([3]), newPage = Data([4])
        try oldInk.write(to: ink)
        try oldPage.write(to: page)
        let record = CoordinatedPairJournal.Record(beforeInk: oldInk, beforePage: oldPage, afterInk: newInk, afterPage: newPage)
        XCTAssertThrowsError(try CoordinatedPairJournal.commit(record, ink: ink, page: page, journal: journal) {
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertEqual(try Data(contentsOf: ink), newInk)
        XCTAssertEqual(try Data(contentsOf: page), oldPage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        let staged = try CoordinatedPairJournal.decode(Data(contentsOf: journal))
        let remote = Data([9])
        try remote.write(to: page)
        XCTAssertThrowsError(try CoordinatedPairJournal.recover(staged, ink: ink, page: page, journal: journal))
        XCTAssertEqual(try Data(contentsOf: page), remote)
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        try oldPage.write(to: page)
        try CoordinatedPairJournal.recover(staged, ink: ink, page: page, journal: journal)
        XCTAssertEqual(try Data(contentsOf: ink), newInk)
        XCTAssertEqual(try Data(contentsOf: page), newPage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    @MainActor
    func testRG95InkConflictMaintainsMatchingPageHash() throws {
        let samples: [(CGPoint, TimeInterval, CGFloat)] = [(CGPoint(x: 10, y: 10), 0, 3), (CGPoint(x: 60, y: 30), 0.1, 3)]
        let first = GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples, created: Date(timeIntervalSince1970: 1))
        let second = GPenTEngine.makeStroke(type: .pen, color: .red, samples: samples, created: Date(timeIntervalSince1970: 2))
        let current = PKDrawing(strokes: [first]).dataRepresentation()
        let other = PKDrawing(strokes: [second]).dataRepresentation()
        let slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                          text: "", ocrText: "", createdAt: .now, version: 0)
        var page = StoredPage(slide: slide, inkHash: SyncIO.hash(current), rev: "old", device: "peer", modified: .now)
        let result = try SyncIO.resolvedInkConflict(current: current, other: other, page: page)
        XCTAssertEqual(result.page.inkHash, SyncIO.hash(result.drawing))
        XCTAssertEqual(try SyncIO.verifiedDrawing(result.drawing, expectedHash: result.page.inkHash).strokes.count, 2)
        XCTAssertEqual(result.page.slide.id, slide.id)
        page.inkHash = ""
        XCTAssertThrowsError(try SyncIO.resolvedInkConflict(current: current, other: other, page: page))
    }

    @MainActor
    func testRG98ImmutableInkRevisionWithOutOfOrderDelivery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mirror = dir.appendingPathComponent("page-drawing.pk")
        let samples: [(CGPoint, TimeInterval, CGFloat)] = [(CGPoint(x: 10, y: 10), 0, 3), (CGPoint(x: 60, y: 30), 0.1, 3)]
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples, created: Date(timeIntervalSince1970: 1))
        let old = PKDrawing(strokes: [stroke]).dataRepresentation()
        let blank = PKDrawing().dataRepresentation()
        let oldHash = InkRevisionStore.digest(old), blankHash = InkRevisionStore.digest(blank)
        try old.write(to: mirror)
        XCTAssertThrowsError(try InkRevisionStore.committed(mirror: mirror, legacyHash: "", snapshotHash: blankHash))
        try InkRevisionStore.publish(blank, notebook: dir, hash: blankHash)
        let read = try InkRevisionStore.committed(mirror: mirror, legacyHash: "", snapshotHash: blankHash)
        XCTAssertTrue(read.drawing.strokes.isEmpty)
        XCTAssertEqual(read.bytes, blank)
        XCTAssertEqual(try Data(contentsOf: mirror), old)
        try InkRevisionStore.publish(old, notebook: dir, hash: oldHash)
        try blank.write(to: mirror)
        XCTAssertEqual(try InkRevisionStore.committed(mirror: mirror, legacyHash: SyncIO.hash(old), snapshotHash: oldHash).drawing.strokes.count, 1)
        XCTAssertThrowsError(try InkRevisionStore.publish(blank, notebook: dir, hash: oldHash))
        XCTAssertThrowsError(try InkRevisionStore.url(notebook: dir, hash: "../escape"))
    }

    @MainActor
    func testRG99WriteReceiptSurvivesCancellationAndCanBeJoined() async {
        let job = StorageIOWorker.submit { !Thread.isMainThread }
        let waiter = Task { await job.value() }
        waiter.cancel()
        let receipt = await waiter.value
        XCTAssertTrue(receipt)
        XCTAssertTrue(job.wait())
    }

    @MainActor
    func testRG100RichGenerationRejectsStaleAcknowledgement() {
        let state = EditorRichTextController(), page = UUID()
        state.stage(NSAttributedString(string: "A"), page: page)
        let first = state.saveGeneration
        state.stage(NSAttributedString(string: "AB"), page: page)
        XCTAssertNotEqual(first, state.saveGeneration)
        XCTAssertTrue(state.dirtyPages.contains(page))
        let second = state.saveGeneration
        state.marginDrafts[page] = 30
        XCTAssertNotEqual(second, state.saveGeneration)
    }

    func testRG102JournalLocationIgnoresDirectoryMarkerButRejectsOtherNotebook() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let withoutSlash = URL(fileURLWithPath: root.path, isDirectory: false)
        let withSlash = URL(fileURLWithPath: root.path, isDirectory: true)
        let plan = AsyncInkCommitPlan(notebook: withoutSlash, baseMetaRevision: "base", metaJSON: Data(), pages: [])
        let encoded = try PropertyListEncoder().encode(plan)
        let decoded = try PropertyListDecoder().decode(AsyncInkCommitPlan.self, from: encoded)
        XCTAssertTrue(AsyncInkCommitPlan.sameNotebookLocation(decoded.notebook, withSlash))
        XCTAssertEqual(AsyncInkCommitPlan.journalURL(withoutSlash), AsyncInkCommitPlan.journalURL(withSlash))
        XCTAssertFalse(AsyncInkCommitPlan.sameNotebookLocation(decoded.notebook, root.appendingPathComponent("other")))
        XCTAssertFalse(AsyncInkCommitPlan.sameNotebookLocation(decoded.notebook, URL(string: "https://example.com/")!))
        let target = AsyncInkCommitPlan.journalURL(withSlash)
        let foreign = root.appendingPathComponent("other", isDirectory: true)
        let foreignJournal = AsyncInkCommitPlan.journalURL(foreign)
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: target); try? fm.removeItem(at: foreignJournal) }
        try encoded.write(to: target, options: .atomic)
        XCTAssertNotNil(try AsyncInkCommitPlan.pendingPlan(withSlash))
        try encoded.write(to: foreignJournal, options: .atomic)
        XCTAssertThrowsError(try AsyncInkCommitPlan.pendingPlan(foreign))
        XCTAssertEqual(try Data(contentsOf: foreignJournal), encoded)
    }

    @MainActor
    func testRG100BatchReplaysUnwrittenPageAfterInterruption() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: SyncIO.pagesDir(dir), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir); try? fm.removeItem(at: AsyncInkCommitPlan.journalURL(dir)) }
        let slides = (0..<2).map { _ in
            Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                  text: "", ocrText: "", createdAt: .now, version: 0)
        }
        let doc = ScanDocument(id: UUID(), title: "Test", createdAt: .now, updatedAt: .now, slides: slides)
        let encoder = JSONEncoder()
        let meta = StoredNotebook(doc, rev: "old-meta")
        try encoder.encode(meta).write(to: SyncIO.metaURL(dir))
        var nextMeta = meta; nextMeta.rev = "next-meta"
        var requests: [AsyncInkCommitPlan.Page] = []
        for slide in slides {
            let old = StoredPage(slide: slide, inkHash: "", rev: "old", device: "test", modified: .now)
            try encoder.encode(old).write(to: SyncIO.pageURL(dir, slide.id))
            var next = old
            next.rev = "new"; next.slide.richText = Data([1, 2, 3])
            requests.append(.init(id: slide.id, baseRevision: "old", baseInkHash: "",
                                  baseSnapshotHash: nil, ink: nil, json: try encoder.encode(next)))
        }
        // Le plan a été préparé avec une URL sans indicateur de répertoire,
        // puis repris après redémarrage avec une URL explicitement répertoire.
        let plan = AsyncInkCommitPlan(notebook: URL(fileURLWithPath: dir.path, isDirectory: false),
                                      baseMetaRevision: meta.rev, metaJSON: try encoder.encode(nextMeta), pages: requests)
        let recoveryDirectory = URL(fileURLWithPath: dir.path, isDirectory: true)
        let receipt = plan.run { if $0 == slides[1].id { throw CocoaError(.fileWriteOutOfSpace) } }
        XCTAssertEqual(receipt.outcome, .interrupted)
        XCTAssertEqual(receipt.completed, [slides[0].id])
        XCTAssertTrue(AsyncInkCommitPlan.hasPending(dir))
        // Le même chemin avec ou sans indicateur de répertoire désigne le lot.
        XCTAssertNotNil(try AsyncInkCommitPlan.pendingPlan(URL(fileURLWithPath: dir.path, isDirectory: true)))
        XCTAssertEqual(SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir))?.rev, "old-meta")
        let secondURL = SyncIO.pageURL(dir, slides[1].id)
        let before = try Data(contentsOf: secondURL)
        var peer = try JSONDecoder().decode(StoredPage.self, from: before)
        peer.rev = "peer"; peer.slide.richText = Data([9])
        let peerBytes = try encoder.encode(peer)
        try peerBytes.write(to: secondURL, options: .atomic)
        // Le lot ne peut plus être rejoué sans décision de réconciliation.
        XCTAssertNotNil(try AsyncInkCommitPlan.pendingPlan(recoveryDirectory), "Le journal désigne le même carnet")
        XCTAssertThrowsError(try AsyncInkCommitPlan.recover(recoveryDirectory))
        XCTAssertTrue(AsyncInkCommitPlan.hasPending(dir))
        XCTAssertEqual(try Data(contentsOf: secondURL), peerBytes)
        XCTAssertEqual(SyncIO.read(StoredPage.self, at: SyncIO.pageURL(dir, slides[0].id))?.rev, "new")
        // Simuler le retour à la base reconnue (fixture de test uniquement).
        try before.write(to: secondURL, options: .atomic)
        XCTAssertTrue(try AsyncInkCommitPlan.recover(recoveryDirectory))
        XCTAssertFalse(AsyncInkCommitPlan.hasPending(dir))
        XCTAssertEqual(SyncIO.read(StoredNotebook.self, at: SyncIO.metaURL(dir))?.rev, "next-meta")
        for slide in slides { XCTAssertEqual(SyncIO.read(StoredPage.self, at: SyncIO.pageURL(dir, slide.id))?.slide.richText, Data([1, 2, 3])) }
    }

    @MainActor
    func testRG101LocalCollectionProtectsReferencesAndRequiresTwoObservations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID(), dir = root.appendingPathComponent(id.uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: SyncIO.pagesDir(dir), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let now = Date.now, old = now.addingTimeInterval(-31 * 86_400)
        let samples: [(CGPoint, TimeInterval, CGFloat)] = [(CGPoint(x: 10, y: 10), 0, 3), (CGPoint(x: 60, y: 30), 0.1, 3)]
        func blob(_ n: Int) throws -> (hash: String, url: URL) {
            let stroke = GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples,
                                               created: Date(timeIntervalSince1970: Double(n)))
            let bytes = PKDrawing(strokes: [stroke]).dataRepresentation()
            let hash = InkRevisionStore.digest(bytes)
            try InkRevisionStore.publish(bytes, notebook: dir, hash: hash)
            let url = try InkRevisionStore.url(notebook: dir, hash: hash)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
            return (hash, url)
        }
        let live = try blob(1), orphan = try blob(2), unused = try blob(3)
        XCTAssertEqual(Set([live.hash, orphan.hash, unused.hash]).count, 3)
        let slides = (0..<2).map { _ in
            Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                  text: "", ocrText: "", createdAt: now, version: 0)
        }
        let doc = ScanDocument(id: id, title: "Test", createdAt: now, updatedAt: now, slides: [slides[0]])
        try JSONEncoder().encode(StoredNotebook(doc, rev: "meta")).write(to: SyncIO.metaURL(dir))
        for (slide, hash) in zip(slides, [live.hash, orphan.hash]) {
            var page = StoredPage(slide: slide, inkHash: String(hash.prefix(24)), rev: "p", device: "test", modified: now)
            page.inkSnapshotHash = hash
            try JSONEncoder().encode(page).write(to: SyncIO.pageURL(dir, slide.id))
        }
        var ledger = InkRevisionMaintenance.Ledger()
        let first = try InkRevisionMaintenance.collect(notebook: dir, localRoot: root, protect: [], now: now, ledger: &ledger)
        XCTAssertEqual(first.removed, 0)
        XCTAssertNotNil(ledger.unreferencedSince[unused.hash])
        let later = now.addingTimeInterval(31 * 86_400)
        let unrelatedRoot = root.appendingPathComponent("external")
        var externalLedger = ledger
        let external = try InkRevisionMaintenance.collect(notebook: dir, localRoot: unrelatedRoot, protect: [], now: later, ledger: &externalLedger)
        XCTAssertEqual(external.removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: unused.url.path))
        let second = try InkRevisionMaintenance.collect(notebook: dir, localRoot: root, protect: [], now: later, ledger: &ledger)
        XCTAssertEqual(second.removed, 1)
        XCTAssertFalse(fm.fileExists(atPath: unused.url.path))
        XCTAssertTrue(fm.fileExists(atPath: live.url.path))
        XCTAssertTrue(fm.fileExists(atPath: orphan.url.path))
        let another = try blob(4)
        ledger.unreferencedSince[another.hash] = old
        let pending = AsyncInkCommitPlan.journalURL(dir)
        try fm.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: pending) }
        try Data([1]).write(to: pending)
        let journalBlocked = try InkRevisionMaintenance.collect(notebook: dir, localRoot: root, protect: [], now: later, ledger: &ledger)
        XCTAssertTrue(journalBlocked.blocked)
        XCTAssertTrue(fm.fileExists(atPath: another.url.path))
        try fm.removeItem(at: pending)
        let broken = SyncIO.pagesDir(dir).appendingPathComponent("unknown.json")
        try Data([1]).write(to: broken)
        ledger.unreferencedSince[another.hash] = old
        let blocked = try InkRevisionMaintenance.collect(notebook: dir, localRoot: root, protect: [], now: later, ledger: &ledger)
        XCTAssertTrue(blocked.blocked)
        XCTAssertTrue(fm.fileExists(atPath: another.url.path))
    }

    func testRG103CatalogPreservesFolderAndTrashSemantics() {
        let parent = LibraryFolder(name: "Cours", parentID: nil)
        var hidden = LibraryFolder(name: "Corbeille", parentID: nil)
        hidden.deletedAt = .now
        let child = LibraryFolder(name: "Sous-dossier", parentID: hidden.id)
        let now = Date.now
        var first = ScanDocument(id: UUID(), title: "A", createdAt: now, updatedAt: now, slides: [])
        first.folderID = parent.id
        var second = ScanDocument(id: UUID(), title: "B", createdAt: now, updatedAt: now, slides: [])
        second.folderID = child.id
        var trashed = first; trashed.id = UUID(); trashed.deletedAt = now
        let index = LibraryCatalogIndex(documents: [first, second, trashed], records: [parent, hidden, child])
        XCTAssertEqual(index.active, [0])
        XCTAssertEqual(index.trash, [2])
        XCTAssertEqual(index.documentsByFolder[parent.id], [0])
        XCTAssertEqual(index.trashedFolders, [1])
        XCTAssertEqual(index.trashedAncestors, [hidden.id, child.id])
        XCTAssertEqual(index.positions[second.id], 1)
    }

    @MainActor
    func testRG104PageObjectsObserveOnlyTheirOwnPage() {
        let objects = EditorPageObjects<[Int]>()
        let a = UUID(), b = UUID()
        objects.replace([a: [1], b: [2]])
        let changedA = expectation(description: "A invalidée")
        let changedB = expectation(description: "B reste stable")
        changedB.isInverted = true
        withObservationTracking { _ = objects.value(for: a) } onChange: { changedA.fulfill() }
        withObservationTracking { _ = objects.value(for: b) } onChange: { changedB.fulfill() }
        XCTAssertEqual(objects.replace([a: [3], b: [2]]), [a])
        wait(for: [changedA, changedB], timeout: 0.1)
        XCTAssertEqual(objects.all[b], [2])
    }


    @MainActor
    func testRG105StoredNotebookAndPageObservation() {
        let scope = LibraryNotebookObservation()
        let date = Date(timeIntervalSince1970: 1)
        func page() -> Slide {
            Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                  text: "", ocrText: "", createdAt: date, version: 0)
        }
        let a = page(), b = page()
        var doc = ScanDocument(id: UUID(), title: "A", createdAt: date, updatedAt: date, slides: [a, b])
        let other = ScanDocument(id: UUID(), title: "B", createdAt: date, updatedAt: date, slides: [])
        let ca = Counter(), cb = Counter(), cc = Counter(), cp = Counter(), co = Counter()
        withObservationTracking { _ = scope.slide(a.id, in: doc.id, current: doc, hint: 0) } onChange: { ca.increment() }
        withObservationTracking { _ = scope.slide(b.id, in: doc.id, current: doc, hint: 1) } onChange: { cb.increment() }
        withObservationTracking { _ = scope.presentation(doc.id, current: doc, cover: true) } onChange: { cc.increment() }
        withObservationTracking { _ = scope.presentation(doc.id, current: doc, cover: false) } onChange: { cp.increment() }
        withObservationTracking { _ = scope.document(other.id, current: other) } onChange: { co.increment() }
        doc.slides[0].text = "Modification"
        doc.updatedAt = date.addingTimeInterval(1)
        scope.refresh { $0 == doc.id ? doc : other }
        XCTAssertEqual(ca.count, 1)
        XCTAssertEqual(cb.count, 0)
        XCTAssertEqual(cp.count, 0)
        XCTAssertEqual(cc.count, 0)
        XCTAssertEqual(co.count, 0)
        doc.slides.swapAt(0, 1)
        scope.refresh { $0 == doc.id ? doc : other }
        XCTAssertEqual(scope.slide(a.id, in: doc.id, current: doc, hint: 1)?.text, "Modification")
        XCTAssertEqual(cb.count, 0)
        doc.title = "Renommé"
        scope.refresh { $0 == doc.id ? doc : other }
        XCTAssertEqual(cc.count, 1)
        XCTAssertEqual(cp.count, 0)
        doc.defaultPaper = "grid"
        scope.refresh { $0 == doc.id ? doc : other }
        XCTAssertEqual(cp.count, 1)
        doc.slides.removeAll { $0.id == b.id }
        scope.refresh { $0 == doc.id ? doc : other }
        XCTAssertEqual(cb.count, 1)
        XCTAssertNil(scope.slide(b.id, in: doc.id, current: doc, hint: nil))
        doc.slides.append(b)
        scope.refresh { $0 == doc.id ? doc : other }
        XCTAssertEqual(scope.slide(b.id, in: doc.id, current: doc, hint: 1), b)
        scope.refresh { _ in nil }
        XCTAssertNil(scope.slide(a.id, in: doc.id, current: nil, hint: nil))
        XCTAssertNil(scope.document(other.id, current: nil))
        XCTAssertEqual(co.count, 1)
    }

    @MainActor
    func testRG106CaptureMembershipIsLocal() {
        let state = EditorCaptureController(), a = UUID(), b = UUID()
        let oa = Counter(), ob = Counter(), na = Counter(), nb = Counter()
        withObservationTracking { _ = state.isRecognizing(a) } onChange: { oa.increment() }
        withObservationTracking { _ = state.isRecognizing(b) } onChange: { ob.increment() }
        withObservationTracking { _ = state.isWritingNotes(a) } onChange: { na.increment() }
        withObservationTracking { _ = state.isWritingNotes(b) } onChange: { nb.increment() }
        state.pendingOCR.insert(a)
        XCTAssertTrue(state.isRecognizing(a))
        XCTAssertEqual(oa.count, 1)
        XCTAssertEqual(ob.count, 0)
        XCTAssertTrue(state.beginNotes(photo: a))
        XCTAssertEqual(na.count, 1)
        XCTAssertEqual(nb.count, 0)
        state.pendingOCR.remove(a)
        state.finishNotes(photo: a)
        XCTAssertFalse(state.isRecognizing(a))
        XCTAssertFalse(state.isWritingNotes(a))
    }

    func testRG107CatalogKeysIgnoreOnlyIrrelevantChanges() {
        let date = Date(timeIntervalSince1970: 1)
        var folder = LibraryFolder(name: "A", parentID: nil)
        var doc = ScanDocument(id: UUID(), title: "A", createdAt: date, updatedAt: date, slides: [])
        doc.folderID = folder.id
        var other = doc; other.id = UUID()
        let folders = LibraryFolderIndex(records: [folder])
        let index = LibraryCatalogIndex(documents: [doc, other], records: [folder], folderIndex: folders)
        doc.title = "Renommé"; doc.favorite = true; doc.defaultPaper = "grid"
        folder.colorHex = "#FFFFFF"; folder.favorite = true
        XCTAssertTrue(index.matchesDocuments([doc, other]))
        XCTAssertTrue(folders.matches([folder]))
        XCTAssertFalse(index.matchesDocuments([other, doc]))
        doc.updatedAt = date.addingTimeInterval(1)
        XCTAssertTrue(index.matchesDocuments([doc, other]), "Le premier carnet reste premier")
        other.updatedAt = date.addingTimeInterval(2)
        XCTAssertFalse(index.matchesDocuments([doc, other]), "Le classement a changé")
        other.updatedAt = date
        doc.updatedAt = date
        doc.folderID = nil
        XCTAssertFalse(index.matchesDocuments([doc, other]))
        doc.folderID = folder.id
        doc.deletedAt = date
        XCTAssertFalse(index.matchesDocuments([doc, other]))
        folder.name = "B"
        XCTAssertFalse(folders.matches([folder]))
        folder.name = "A"; folder.deletedAt = date
        XCTAssertFalse(folders.matches([folder]))
    }

    /// Mesure descriptive sur le simulateur, sans seuil dépendant du runner.
    /// L'assertion déterministe vérifie le fan-out réel de l'observation.
    @MainActor
    func testRG108ObservationAndCatalogBenchmark() {
        let date = Date(timeIntervalSince1970: 1)
        func milliseconds(_ seconds: TimeInterval) -> String { String(format: "%.4f", seconds * 1000) }
        func distribution(_ samples: [TimeInterval]) -> String {
            let sorted = samples.sorted()
            return "p50=\(milliseconds(sorted[sorted.count / 2])) ms p95=\(milliseconds(sorted[Int(Double(sorted.count - 1) * 0.95)])) ms"
        }
        for count in [10, 100, 500] {
            let slides = (0..<count).map { _ in
                Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                      text: "", ocrText: "", createdAt: date, version: 0)
            }
            var doc = ScanDocument(id: UUID(), title: "Bench", createdAt: date, updatedAt: date, slides: slides)
            let scope = LibraryNotebookObservation()
            let counters = slides.map { _ in Counter() }
            for i in slides.indices {
                let counter = counters[i]
                withObservationTracking {
                    _ = scope.slide(slides[i].id, in: doc.id, current: doc, hint: i)
                } onChange: { counter.increment() }
            }
            doc.slides[0].text = "A"
            scope.refresh { _ in doc }
            XCTAssertEqual(counters.reduce(0) { $0 + $1.count }, 1)
            var mutation: [TimeInterval] = []
            let records = (0..<count).map { LibraryFolder(name: "Dossier \($0)", parentID: nil) }
            let documents = (0..<count).map { i in
                ScanDocument(id: UUID(), title: "Carnet \(i)", createdAt: date,
                             updatedAt: date.addingTimeInterval(Double(i)), slides: [])
            }
            let folderIndex = LibraryFolderIndex(records: records)
            let catalog = LibraryCatalogIndex(documents: documents, records: records, folderIndex: folderIndex)
            var changed = documents
            changed[0].title = "Renommé"
            var validation: [TimeInterval] = [], rebuild: [TimeInterval] = [], reuseFolders: [TimeInterval] = []
            for iteration in 0..<32 {
                doc.slides[0].text = String(iteration)
                var start = ProcessInfo.processInfo.systemUptime
                scope.refresh { _ in doc }
                let mutationTime = ProcessInfo.processInfo.systemUptime - start
                start = ProcessInfo.processInfo.systemUptime
                let matches = catalog.matchesDocuments(changed)
                let validationTime = ProcessInfo.processInfo.systemUptime - start
                XCTAssertTrue(matches)
                start = ProcessInfo.processInfo.systemUptime
                let fresh = LibraryCatalogIndex(documents: changed, records: records)
                let rebuildTime = ProcessInfo.processInfo.systemUptime - start
                start = ProcessInfo.processInfo.systemUptime
                let partial = LibraryCatalogIndex(documents: changed, records: records, folderIndex: folderIndex)
                let partialTime = ProcessInfo.processInfo.systemUptime - start
                XCTAssertEqual(fresh.sorted, partial.sorted)
                XCTAssertEqual(fresh.foldersByParent, partial.foldersByParent)
                if iteration >= 2 {
                    mutation.append(mutationTime); validation.append(validationTime)
                    rebuild.append(rebuildTime); reuseFolders.append(partialTime)
                }
            }
            print("P2-BENCH n=\(count) fanout=1/\(count) page-refresh \(distribution(mutation)); catalog-check \(distribution(validation)); full-rebuild \(distribution(rebuild)); reuse-folders \(distribution(reuseFolders))")
        }
    }


    @MainActor
    func testRG109SelectionAndLassoInvalidateOnlyAffectedPages() {
        let state = EditorSelectionController(), a = UUID(), b = UUID(), c = UUID()
        let sa = Counter(), sb = Counter(), sc = Counter(), la = Counter(), lb = Counter()
        withObservationTracking { _ = state.selection(on: a) } onChange: { sa.increment() }
        withObservationTracking { _ = state.selection(on: b) } onChange: { sb.increment() }
        withObservationTracking { _ = state.selection(on: c) } onChange: { sc.increment() }
        state.selection = EditorSelection(pageID: a, strokes: [], boxes: [], images: [], bounds: .zero)
        XCTAssertEqual(sa.count, 1)
        XCTAssertEqual(sb.count, 0)
        XCTAssertEqual(sc.count, 0)
        let removed = Counter()
        withObservationTracking { _ = state.selection(on: a) } onChange: { removed.increment() }
        state.selection?.pageID = b
        XCTAssertEqual(removed.count, 1)
        XCTAssertEqual(sb.count, 1)
        XCTAssertEqual(sc.count, 0)
        XCTAssertNil(state.selection(on: a))
        XCTAssertEqual(state.selection(on: b)?.pageID, b)
        state.selection = nil
        XCTAssertNil(state.selection(on: b))

        withObservationTracking { _ = state.lassoPath(on: a) } onChange: { la.increment() }
        withObservationTracking { _ = state.lassoPath(on: b) } onChange: { lb.increment() }
        state.lassoPageID = a
        state.lassoPath = [CGPoint(x: 10, y: 20), CGPoint(x: 20, y: 30)]
        XCTAssertEqual(la.count, 1)
        XCTAssertEqual(lb.count, 0)
        XCTAssertTrue(state.lassoPath(on: b).isEmpty)
        state.lassoPageID = b
        XCTAssertEqual(lb.count, 1)
        XCTAssertTrue(state.lassoPath(on: a).isEmpty)
        XCTAssertEqual(state.lassoPath(on: b).count, 2)
        state.lassoPath = []
        state.lassoPageID = nil
        XCTAssertTrue(state.lassoPath(on: b).isEmpty)
    }

    func testRG110CatalogTimestampChangesPreserveOnlyStableOrder() {
        let date = Date(timeIntervalSince1970: 1)
        var a = ScanDocument(id: UUID(), title: "A", createdAt: date, updatedAt: date, slides: [])
        var b = ScanDocument(id: UUID(), title: "B", createdAt: date, updatedAt: date.addingTimeInterval(1), slides: [])
        let index = LibraryCatalogIndex(documents: [a, b], records: [])
        XCTAssertEqual(index.sorted, [1, 0])
        b.updatedAt = date.addingTimeInterval(2)
        XCTAssertTrue(index.matchesDocuments([a, b]))
        a.updatedAt = b.updatedAt
        XCTAssertFalse(index.matchesDocuments([a, b]), "L'égalité doit respecter l'ordre stable original")
        a.deletedAt = date; b.deletedAt = date.addingTimeInterval(1)
        let trash = LibraryCatalogIndex(documents: [a, b], records: [])
        b.deletedAt = date.addingTimeInterval(2)
        XCTAssertTrue(trash.matchesDocuments([a, b]))
        a.deletedAt = b.deletedAt
        XCTAssertFalse(trash.matchesDocuments([a, b]))
        a.deletedAt = nil
        XCTAssertFalse(trash.matchesDocuments([a, b]))
    }


    @MainActor
    func testRG111DirectObjectMutationAndIndividualObservation() {
        let items = EditorPageItems<TextBox>(), a = UUID(), b = UUID()
        let x = TextBox(text: "A", center: .zero), y = TextBox(text: "B", center: .zero)
        items.set([x, y], on: a); items.set([y], on: b)
        let cx = Counter(), cy = Counter(), cb = Counter(), ca = Counter(), cp = Counter()
        withObservationTracking { _ = items.hasValue(for: a) } onChange: { cp.increment() }
        withObservationTracking { _ = items.object(x.id, on: a) } onChange: { cx.increment() }
        withObservationTracking { _ = items.object(y.id, on: a) } onChange: { cy.increment() }
        withObservationTracking { _ = items.value(for: b) } onChange: { cb.increment() }
        withObservationTracking { _ = items.value(for: a) } onChange: { ca.increment() }
        XCTAssertEqual(items.pages(for: y.id), [a, b])
        XCTAssertTrue(items.update(x.id, on: a) { $0.text = "C" })
        XCTAssertEqual(cx.count, 1); XCTAssertEqual(cy.count, 0)
        XCTAssertEqual(ca.count, 1); XCTAssertEqual(cb.count, 0)
        XCTAssertEqual(cp.count, 0)
        XCTAssertEqual(items.object(x.id, on: a)?.text, "C")
        XCTAssertFalse(items.update(x.id, on: a) { $0.text = "C" })
        items.set(nil, on: a)
        XCTAssertEqual(cp.count, 1)
        XCTAssertNil(items.object(x.id, on: a))
        XCTAssertEqual(items.pages(for: y.id), [b])
        items.retainPages([b])
        XCTAssertEqual(items.object(y.id, on: b), y)
    }

    @MainActor
    func testRG112InkPageRevisionsAndBulkReplacement() {
        let ink = EditorInkController(), a = UUID(), b = UUID()
        ink.replaceAll([a: PKDrawing(), b: PKDrawing()])
        let ca = Counter(), cb = Counter()
        let priorB = ink.pageRevision(b)
        withObservationTracking { _ = ink.drawing(on: a) } onChange: { ca.increment() }
        withObservationTracking { _ = ink.drawing(on: b) } onChange: { cb.increment() }
        let samples: [(CGPoint, TimeInterval, CGFloat)] = [(CGPoint(x: 10, y: 10), 0, 3), (CGPoint(x: 60, y: 30), 0.1, 3)]
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples, created: Date(timeIntervalSince1970: 1))
        ink.record(PKDrawing(strokes: [stroke]), page: a)
        XCTAssertEqual(ca.count, 1); XCTAssertEqual(cb.count, 0)
        XCTAssertEqual(ink.pageRevision(b), priorB)
        ink.replaceAll([a: PKDrawing(), b: PKDrawing()])
        XCTAssertEqual(ink.drawing(on: a)?.strokes.count, 0)
        XCTAssertEqual(ink.pageRevision(b), priorB)
        XCTAssertEqual(cb.count, 0)
    }


    @MainActor
    func testRG113ScopedFocusAndObserverLifecycle() {
        let a = UUID(), b = UUID(), c = UUID()
        let focus = EditorScopedFocus<EditorRichFocus>(key: { $0.page })
        let ca = Counter(), cb = Counter(), cc = Counter()
        withObservationTracking { _ = focus.value(for: a) } onChange: { ca.increment() }
        withObservationTracking { _ = focus.value(for: b) } onChange: { cb.increment() }
        withObservationTracking { _ = focus.value(for: c) } onChange: { cc.increment() }
        focus.set(EditorRichFocus(page: a, location: 5, token: 1))
        XCTAssertEqual(ca.count, 1); XCTAssertEqual(cb.count, 0)
        let lost = Counter()
        withObservationTracking { _ = focus.value(for: a) } onChange: { lost.increment() }
        focus.set(EditorRichFocus(page: b, location: 2, token: 2))
        XCTAssertEqual(lost.count, 1); XCTAssertEqual(cb.count, 1); XCTAssertEqual(cc.count, 0)
        XCTAssertNil(focus.value(for: a))
        XCTAssertEqual(focus.value(for: b)?.location, 2)

        let scope = LibraryNotebookObservation(), owner = UUID(), replacement = UUID()
        let date = Date(timeIntervalSince1970: 1)
        let slide = Slide(id: a, hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                          text: "", ocrText: "", createdAt: date, version: 0)
        var doc = ScanDocument(id: UUID(), title: "Test", createdAt: date, updatedAt: date, slides: [slide])
        scope.begin(doc.id, owner: owner)
        _ = scope.slide(a, in: doc.id, current: doc, hint: 0)
        _ = scope.slide(b, in: doc.id, current: doc, hint: nil)
        XCTAssertEqual(scope.observedPageCount(in: doc.id), 2)
        scope.retainPages([a], in: doc.id, owner: owner)
        XCTAssertEqual(scope.observedPageCount(in: doc.id), 1)
        let meta = Counter()
        withObservationTracking { _ = scope.metadata(doc.id, current: doc) } onChange: { meta.increment() }
        doc.slides[0].text = "Changed"
        scope.updatePage(doc.slides[0], in: doc, position: 0)
        doc.updatedAt = date.addingTimeInterval(1)
        scope.updateMetadata(doc)
        XCTAssertEqual(meta.count, 0)
        doc.title = "Renamed"
        scope.updateMetadata(doc)
        XCTAssertEqual(meta.count, 1)
        scope.begin(doc.id, owner: replacement)
        _ = scope.slide(a, in: doc.id, current: doc, hint: 0, owner: replacement)
        scope.end(doc.id, owner: owner)
        XCTAssertEqual(scope.observedPageCount(in: doc.id), 1)
        scope.end(doc.id, owner: replacement)
        XCTAssertEqual(scope.observedPageCount(in: doc.id), 0)
        XCTAssertEqual(scope.slide(a, in: doc.id, current: doc, hint: 0, owner: replacement)?.text, "Changed")
        XCTAssertEqual(scope.observedPageCount(in: doc.id), 0, "Une vue fermée ne recrée pas d'observateurs")
    }

    func testRG114IncrementalCatalogMatchesFullRebuild() {
        let date = Date(timeIntervalSince1970: 1)
        let folder = LibraryFolder(name: "A", parentID: nil)
        var hidden = LibraryFolder(name: "B", parentID: nil); hidden.deletedAt = date
        var docs = (0..<40).map { i in
            var doc = ScanDocument(id: UUID(), title: String(i), createdAt: date,
                                   updatedAt: date.addingTimeInterval(Double(i % 4)), slides: [])
            doc.folderID = i % 3 == 0 ? hidden.id : (i % 3 == 1 ? folder.id : nil)
            if i % 7 == 0 { doc.deletedAt = date }
            return doc
        }
        let folders = [folder, hidden]
        var index = LibraryCatalogIndex(documents: docs, records: folders)
        for iteration in 0..<120 {
            let i = (iteration * 17) % docs.count
            docs[i].updatedAt = date.addingTimeInterval(Double((iteration * 13) % 11))
            if iteration % 3 == 0 { docs[i].folderID = iteration % 2 == 0 ? hidden.id : folder.id }
            if iteration % 5 == 0 { docs[i].deletedAt = docs[i].deletedAt == nil ? date.addingTimeInterval(Double(iteration)) : nil }
            XCTAssertTrue(index.updateDocument(at: i, documents: docs))
            let fresh = LibraryCatalogIndex(documents: docs, records: folders)
            XCTAssertEqual(index.sorted, fresh.sorted)
            XCTAssertEqual(index.active, fresh.active)
            XCTAssertEqual(index.trash, fresh.trash)
            XCTAssertEqual(index.documentsByFolder, fresh.documentsByFolder)
        }
    }


    func testRG114ReconcileKeysBeforeIncrementalUpdate() {
        let date = Date(timeIntervalSince1970: 1)
        let a = ScanDocument(id: UUID(), title: "A", createdAt: date,
                             updatedAt: date.addingTimeInterval(10), slides: [])
        let b = ScanDocument(id: UUID(), title: "B", createdAt: date, updatedAt: date, slides: [])
        var docs = [a, b]
        var index = LibraryCatalogIndex(documents: docs, records: [])
        docs[1].updatedAt = date.addingTimeInterval(9)
        XCTAssertTrue(index.reconcileDocuments(docs))
        docs[0].updatedAt = date.addingTimeInterval(5)
        XCTAssertTrue(index.updateDocument(at: 0, documents: docs))
        XCTAssertEqual(index.sorted, [1, 0])
        docs[1].updatedAt = date
        XCTAssertFalse(index.reconcileDocuments(docs), "Un ancien cache ne doit pas masquer un changement d'ordre")
    }

    @MainActor
    func testRG116DirectMutationBenchmark() {
        func summary(_ samples: [TimeInterval]) -> String {
            let sorted = samples.sorted()
            func ms(_ t: TimeInterval) -> String { String(format: "%.4f", t * 1000) }
            return "p50=\(ms(sorted[sorted.count / 2])) ms p95=\(ms(sorted[Int(Double(sorted.count - 1) * 0.95)])) ms"
        }
        let date = Date(timeIntervalSince1970: 1)
        for count in [10, 100, 500] {
            let ids = (0..<count).map { _ in UUID() }
            let values = ids.map { _ in TextBox(text: "initial", center: .zero) }
            let initial = Dictionary(uniqueKeysWithValues: zip(ids, values.map { [$0] }))
            let direct = EditorPageItems<TextBox>(), bulk = EditorPageItems<TextBox>()
            direct.replace(initial); bulk.replace(initial)
            let folders = [LibraryFolder(name: "Cours", parentID: nil)]
            var docs = (0..<count).map { i in
                var doc = ScanDocument(id: UUID(), title: String(i), createdAt: date,
                                       updatedAt: date.addingTimeInterval(Double(i)), slides: [])
                doc.folderID = i % 2 == 0 ? folders[0].id : nil
                return doc
            }
            var index = LibraryCatalogIndex(documents: docs, records: folders)
            var one: [TimeInterval] = [], all: [TimeInterval] = [], incremental: [TimeInterval] = [], rebuild: [TimeInterval] = []
            for iteration in 0..<32 {
                let target = iteration % count, id = ids[target], object = values[target].id
                let value = "new \(iteration)"
                var start = ProcessInfo.processInfo.systemUptime
                let changed = direct.update(object, on: id) { $0.text = value }
                let localTime = ProcessInfo.processInfo.systemUptime - start
                XCTAssertTrue(changed)
                start = ProcessInfo.processInfo.systemUptime
                var snapshot = bulk.all
                snapshot[id]?[0].text = value
                let changedPages = bulk.replace(snapshot)
                let bulkTime = ProcessInfo.processInfo.systemUptime - start
                XCTAssertEqual(changedPages, [id])
                docs[target].updatedAt = date.addingTimeInterval(Double(count + iteration))
                start = ProcessInfo.processInfo.systemUptime
                let updated = index.updateDocument(at: target, documents: docs)
                let indexTime = ProcessInfo.processInfo.systemUptime - start
                XCTAssertTrue(updated)
                start = ProcessInfo.processInfo.systemUptime
                let fresh = LibraryCatalogIndex(documents: docs, records: folders)
                let rebuildTime = ProcessInfo.processInfo.systemUptime - start
                XCTAssertEqual(index.sorted, fresh.sorted)
                XCTAssertEqual(index.documentsByFolder, fresh.documentsByFolder)
                if iteration >= 2 {
                    one.append(localTime); all.append(bulkTime); incremental.append(indexTime); rebuild.append(rebuildTime)
                }
            }
            XCTAssertEqual(direct.all, bulk.all)
            print("P22-BENCH n=\(count) direct \(summary(one)); bulk \(summary(all)); incremental \(summary(incremental)); rebuild \(summary(rebuild))")
        }
    }

    func testRG99MetadataCompareAndPublishRejectsStaleBytes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("document.json")
        let original = Data([1]), concurrent = Data([2]), next = Data([3])
        try concurrent.write(to: url)
        XCTAssertThrowsError(try AsyncInkCommitPlan.compareAndPublish(next, expected: original, at: url))
        XCTAssertEqual(try Data(contentsOf: url), concurrent)
        _ = try AsyncInkCommitPlan.compareAndPublish(next, expected: concurrent, at: url)
        XCTAssertEqual(try Data(contentsOf: url), next)
    }

    func testRG95FirstDrawingAndBinaryJournal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ink = dir.appendingPathComponent("ink")
        let page = dir.appendingPathComponent("page")
        let journal = dir.appendingPathComponent("journal")
        let oldPage = Data([2]), newInk = Data([3]), newPage = Data([4])
        try oldPage.write(to: page)
        let record = CoordinatedPairJournal.Record(beforeInk: nil, beforePage: oldPage, afterInk: newInk, afterPage: newPage)
        XCTAssertThrowsError(try CoordinatedPairJournal.commit(record, ink: ink, page: page, journal: journal) {
            throw CocoaError(.fileWriteOutOfSpace)
        })
        let bytes = try Data(contentsOf: journal)
        XCTAssertEqual(bytes.prefix(8), Data("bplist00".utf8))
        let staged = try CoordinatedPairJournal.decode(bytes)
        XCTAssertNil(staged.beforeInk)
        try CoordinatedPairJournal.recover(staged, ink: ink, page: page, journal: journal)
        XCTAssertEqual(try Data(contentsOf: ink), newInk)
        XCTAssertEqual(try Data(contentsOf: page), newPage)
    }

    func testRG95PairRejectsStalePreparationBeforeWriting() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ink = dir.appendingPathComponent("ink")
        let page = dir.appendingPathComponent("page")
        let journal = dir.appendingPathComponent("journal")
        let remote = Data([7])
        try remote.write(to: page)
        let record = CoordinatedPairJournal.Record(beforeInk: nil, beforePage: Data([2]),
                                                    afterInk: Data([3]), afterPage: Data([4]))
        XCTAssertThrowsError(try CoordinatedPairJournal.commit(record, ink: ink, page: page, journal: journal))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ink.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: page), remote)
    }

    @MainActor
    func testRG94JournalVisitsOnlyChangedPageAndRetainsFailedWrites() {
        let writer = EditorPersistenceController()
        let pages = (0..<500).map { _ in UUID() }
        let page = pages[217]
        let box = TextBox(text: "Note", center: .zero, width: 60, fontSize: 12, colorHex: "#000000")
        var boxes: [UUID: [TextBox]] = [:]
        func prepare() -> EditorPersistenceController.Prepared {
            writer.prepare(pages: pages, drawings: [:], boxes: boxes, images: [:], photos: [:],
                           selection: nil, onlyChanged: true, useJournal: true)
        }
        let initial = prepare()
        XCTAssertEqual(initial.inspectedPages, 500)
        writer.confirm(initial)
        XCTAssertEqual(prepare().inspectedPages, 0)
        let before = boxes
        boxes[page] = [box]
        writer.markChanges(before: before, after: boxes)
        let changed = prepare()
        XCTAssertEqual(changed.inspectedPages, 1)
        XCTAssertEqual(Set(changed.notes.keys), [page])
        XCTAssertFalse(writer.write(changed, save: { _ in [] }, hasPendingWrites: { true }).confirmed)
        XCTAssertEqual(prepare().inspectedPages, 1)
        writer.confirm(changed)
        XCTAssertEqual(prepare().inspectedPages, 0)
        writer.markAllChanged()
        XCTAssertEqual(prepare().inspectedPages, 500)
        let stale = prepare()
        writer.markChanged(page)
        writer.confirm(stale)
        XCTAssertEqual(prepare().inspectedPages, 500, "Une confirmation périmée ne devient pas la référence")
    }

    @MainActor
    func testRG89SnapshotDeltaPreservesAllCollectionsAndDeletedKeys() {
        let a = UUID(), b = UUID()
        let box = TextBox(text: "Note", center: CGPoint(x: 20, y: 30), width: 60, fontSize: 12, colorHex: "#000000")
        let first = EditorHistorySnapshot(inks: [a: PKDrawing()], rich: [a: NSAttributedString(string: "Avant")],
                                          boxes: [a: [box]], images: [:], photos: [:], margins: [a: 20])
        var second = first
        second.inks[a] = nil
        second.inks[b] = PKDrawing()
        second.rich[a] = NSAttributedString(string: "Après")
        second.boxes[a] = []
        second.margins[a] = nil
        let delta = EditorHistorySnapshot.Delta(before: first, after: second)
        XCTAssertEqual(delta.changedEntries, 5)
        let history = EditorHistoryController(initial: first, makeStep: EditorHistorySnapshot.step)
        history.record(second)
        let restored = history.undo()
        XCTAssertNotNil(restored?.inks[a])
        XCTAssertNil(restored?.inks[b])
        XCTAssertEqual(restored?.rich[a]?.string, "Avant")
        XCTAssertEqual(restored?.boxes[a], [box])
        XCTAssertEqual(restored?.margins[a], 20)
        let redone = history.redo()
        XCTAssertNil(redone?.inks[a])
        XCTAssertNotNil(redone?.inks[b])
        XCTAssertEqual(redone?.rich[a]?.string, "Après")
        XCTAssertEqual(redone?.boxes[a], [])
        XCTAssertNil(redone?.margins[a])
    }

    @MainActor
    func testRG89DifferentialSaveAndFailureRecovery() {
        let writer = EditorPersistenceController()
        let a = UUID(), b = UUID()
        let box = TextBox(text: "Note", center: .zero, width: 60, fontSize: 12, colorHex: "#000000")
        let pages = [a, b]
        func prepare(boxes: [UUID: [TextBox]] = [:], onlyChanged: Bool = true) -> EditorPersistenceController.Prepared {
            writer.prepare(pages: pages, drawings: [:], boxes: boxes, images: [:], photos: [:], selection: nil,
                           onlyChanged: onlyChanged)
        }
        let initial = prepare()
        XCTAssertEqual(Set(initial.notes.keys), Set(pages))
        writer.confirm(initial)
        var writes = 0
        let empty = writer.write(prepare(), save: { _ in writes += 1; return [] }, hasPendingWrites: { false })
        XCTAssertTrue(empty.confirmed)
        XCTAssertEqual(writes, 0)
        writer.record(at: 1)
        let changed = prepare(boxes: [a: [box]])
        XCTAssertEqual(Set(changed.notes.keys), [a])
        XCTAssertEqual(changed.notes[a]?.inkDirty, false)
        XCTAssertFalse(writer.write(changed, save: { _ in [] }, hasPendingWrites: { true }).confirmed)
        XCTAssertTrue(writer.isDirty)
        XCTAssertEqual(Set(prepare(boxes: [a: [box]]).notes.keys), [a])
        let retry = prepare(boxes: [a: [box]], onlyChanged: false)
        XCTAssertEqual(Set(retry.notes.keys), Set(pages))
        XCTAssertTrue(writer.write(retry, save: { _ in [] }, hasPendingWrites: { false }).confirmed)
        XCTAssertTrue(prepare(boxes: [a: [box]]).notes.isEmpty)
        XCTAssertEqual(Set(prepare().notes.keys), [a]) // effacement réel, pas une absence de changement
        writer.invalidateBaseline()
        XCTAssertEqual(Set(prepare().notes.keys), Set(pages))
    }

    @MainActor
    func testRG89SelectedObjectsAreIncludedInDifferentialSave() {
        let writer = EditorPersistenceController()
        let a = UUID()
        let box = TextBox(text: "Sélection", center: .zero, width: 60, fontSize: 12, colorHex: "#000000")
        let original = writer.prepare(pages: [a], drawings: [:], boxes: [a: [box]], images: [:], photos: [:], selection: nil)
        writer.confirm(original)
        let overlay = EditorPersistenceController.Overlay(pageID: a, boxes: [box], images: [], photos: [])
        let lifted = writer.prepare(pages: [a], drawings: [:], boxes: [:], images: [:], photos: [:], selection: overlay, onlyChanged: true)
        XCTAssertTrue(lifted.notes.isEmpty, "Un objet sélectionné ne doit pas être enregistré comme supprimé")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    @MainActor
    func testRG89ObservationInvalidatesOnlyTargetPageAndGlobalEpoch() {
        let revisions = PageObservationRevisions()
        let a = UUID(), b = UUID()
        let observedA = Counter(), observedB = Counter()
        withObservationTracking { _ = revisions.key(for: a) } onChange: { observedA.increment() }
        withObservationTracking { _ = revisions.key(for: b) } onChange: { observedB.increment() }
        revisions.invalidate(a)
        XCTAssertEqual(observedA.count, 1)
        XCTAssertEqual(observedB.count, 0)
        revisions.invalidateAll()
        XCTAssertEqual(observedB.count, 1)
    }

    @MainActor
    func testRG89TextChangeDoesNotInvalidateNeighbour() {
        let controller = EditorRichTextController()
        let a = UUID(), b = UUID()
        let oldA = controller.pageKey(a), oldB = controller.pageKey(b)
        controller.stage(NSAttributedString(string: "Texte"), page: a)
        XCTAssertNotEqual(controller.pageKey(a), oldA)
        XCTAssertEqual(controller.pageKey(b), oldB)
        let changed = controller.pageKey(a)
        controller.stage(NSAttributedString(string: "Texte"), page: a)
        XCTAssertEqual(controller.pageKey(a), changed)
        controller.discardCleanCache()
        XCTAssertNotEqual(controller.pageKey(b), oldB)
        XCTAssertEqual(controller.cachedTexts[a]?.string, "Texte")
    }

    @MainActor
    func testRG89MarkerRasterReusedForIdenticalDrawing() throws {
        let samples: [(CGPoint, TimeInterval, CGFloat)] = [(CGPoint(x: 10, y: 10), 0, 3), (CGPoint(x: 80, y: 30), 0.1, 3)]
        let pen = GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples, created: Date())
        let marker = GPenTEngine.makeStroke(type: .monoline, color: UIColor.yellow.withAlphaComponent(0.5),
                                            samples: samples, created: Date())
        let source = PageMarkerSource()
        let drawing = PKDrawing(strokes: [pen, marker])
        source.setDrawing(drawing)
        let first = try XCTUnwrap(source.writingRaster?.image)
        source.setDrawing(drawing)
        XCTAssertTrue(source.writingRaster?.image === first)
        XCTAssertEqual(source.committedCount, 1)
        source.setDrawing(PKDrawing(strokes: [marker]))
        XCTAssertNil(source.writingRaster)
        XCTAssertEqual(source.committedCount, 1)
        source.setDrawing(PKDrawing(strokes: [pen]))
        XCTAssertFalse(source.needsComposite)
        XCTAssertEqual(source.committedCount, 0)
    }

    @MainActor
    func testRG89IndependentEmptyDrawingsAndRealInkDeletion() {
        let a = PKDrawing(), b = PKDrawing()
        XCTAssertTrue(EditorInkEquality.same(a, b))
        let page = UUID()
        let delta = EditorHistorySnapshot.Delta(
            before: EditorHistorySnapshot(inks: [page: a], boxes: [:], images: [:], photos: [:]),
            after: EditorHistorySnapshot(inks: [page: b], boxes: [:], images: [:], photos: [:]))
        XCTAssertEqual(delta.changedEntries, 0)
        let samples: [(CGPoint, TimeInterval, CGFloat)] = [(CGPoint(x: 10, y: 10), 0, 3), (CGPoint(x: 80, y: 30), 0.1, 3)]
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples, created: Date())
        let nonempty = PKDrawing(strokes: [stroke])
        XCTAssertFalse(EditorInkEquality.same(a, nonempty))
        XCTAssertFalse(EditorInkEquality.same(nonempty, b))
        let writer = EditorPersistenceController()
        func prepare(_ drawing: PKDrawing) -> EditorPersistenceController.Prepared {
            writer.prepare(pages: [page], drawings: [page: drawing], boxes: [:], images: [:],
                           photos: [:], selection: nil, onlyChanged: true)
        }
        writer.confirm(prepare(nonempty))
        let deletion = prepare(a)
        XCTAssertEqual(deletion.notes[page]?.inkDirty, true)
        XCTAssertEqual(deletion.notes[page]?.drawing.strokes.count, 0)
        writer.confirm(deletion)
        XCTAssertTrue(prepare(b).notes.isEmpty)
        XCTAssertEqual(prepare(nonempty).notes[page]?.inkDirty, true)
    }
}
