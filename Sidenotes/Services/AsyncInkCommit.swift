import Foundation

/// Un reçu n'est jamais abandonné à cause de l'annulation d'une Task après
/// publication. Le verrou protège uniquement la valeur terminale ; le groupe
/// permet une barrière synchrone exceptionnelle (fermeture/commande structurelle).
final class StorageWriteJob<Value: Sendable>: @unchecked Sendable {
    private let completion = DispatchGroup()
    private let lock = NSLock()
    private var terminal: Value?

    init(queue: DispatchQueue, operation: @escaping @Sendable () -> Value) {
        completion.enter()
        queue.async {
            let value = operation()
            self.lock.lock()
            self.terminal = value
            self.lock.unlock()
            self.completion.leave()
        }
    }

    private func result() -> Value {
        lock.lock()
        defer { lock.unlock() }
        // Invariant : seul un groupe terminé autorise cette lecture.
        return terminal!
    }

    func wait() -> Value { completion.wait(); return result() }

    func value() async -> Value {
        await withCheckedContinuation { continuation in
            completion.notify(queue: .global(qos: .utility)) {
                continuation.resume(returning: self.result())
            }
        }
    }
}

/// Plan immuable, sans UIKit, PencilKit ou modèle observable transmis entre acteurs.
struct AsyncInkCommitPlan: Sendable {
    let notebook: URL
    let page: UUID
    let basePageRevision: String
    let baseMetaRevision: String
    let baseInkHash: String
    let baseSnapshotHash: String?
    let ink: Data
    let pageJSON: Data
    let metaJSON: Data

    enum Outcome: Sendable { case notStarted, interrupted, pageOnly, committed }

    struct Receipt: Sendable {
        let outcome: Outcome
        let pageDate: Date?
        let metaDate: Date?
    }

    func run() -> Receipt {
        let metaURL = SyncIO.metaURL(notebook)
        let pageURL = SyncIO.pageURL(notebook, page)
        let mirror = notebook.appendingPathComponent(page.uuidString + "-drawing.pk")
        let rejected = Receipt(outcome: .notStarted, pageDate: nil, metaDate: nil)
        let oldPageBytes: Data
        let oldMetaBytes: Data
        let oldInk: Data?
        let next: StoredPage
        do {
            guard !PageWriteJournal.hasPending(notebook: notebook, page: page),
                  let pageBytes = try CoordinatedPairJournal.readExisting(pageURL),
                  let metaBytes = try CoordinatedPairJournal.readExisting(metaURL) else { return rejected }
            let old = try JSONDecoder().decode(StoredPage.self, from: pageBytes)
            let meta = try JSONDecoder().decode(StoredNotebook.self, from: metaBytes)
            let candidate = try JSONDecoder().decode(StoredPage.self, from: pageJSON)
            let newMeta = try JSONDecoder().decode(StoredNotebook.self, from: metaJSON)
            guard old.rev == basePageRevision, old.slide.id == page,
                  old.inkHash == baseInkHash, old.inkSnapshotHash == baseSnapshotHash,
                  meta.rev == baseMetaRevision, NotebookFormat.canWrite(stored: meta.format),
                  meta.id == newMeta.id, meta.pageOrder == newMeta.pageOrder,
                  meta.slides == nil, newMeta.slides == nil,
                  old.slide.aligningLecturePhotos() == candidate.slide,
                  candidate.slide.id == page, meta.pageOrder.contains(page),
                  candidate.inkSnapshotHash != nil else { return rejected }
            let currentInk = try CoordinatedPairJournal.readExisting(mirror)
            let drawing = try InkRevisionStore.verifyMirror(currentInk, page: old)
            if old.inkHash.isEmpty, old.inkSnapshotHash == nil, !drawing.strokes.isEmpty { return rejected }
            oldPageBytes = pageBytes
            oldMetaBytes = metaBytes
            oldInk = currentInk
            next = candidate
        } catch { return rejected }

        let pageDate: Date?
        do {
            pageDate = try PageWriteJournal.commit(notebook: notebook, page: page, beforeInk: oldInk,
                                                    beforePage: oldPageBytes, afterInk: ink, afterPage: next)
        } catch {
            return Receipt(outcome: .interrupted, pageDate: nil, metaDate: nil)
        }
        do {
            let metaDate = try Self.compareAndPublish(metaJSON, expected: oldMetaBytes, at: metaURL)
            return Receipt(outcome: .committed, pageDate: pageDate, metaDate: metaDate)
        } catch {
            return Receipt(outcome: .pageOnly, pageDate: pageDate, metaDate: nil)
        }
    }

    static func compareAndPublish(_ bytes: Data, expected: Data, at url: URL) throws -> Date? {
        var coordinationError: NSError?
        var failure: Error?
        var completed = false
        var date: Date?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing,
                                        error: &coordinationError) { coordinated in
            do {
                guard try Data(contentsOf: coordinated) == expected else { throw CocoaError(.fileWriteUnknown) }
                try bytes.write(to: coordinated, options: .atomic)
                date = SyncIO.modificationDate(coordinated)
                completed = true
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
        guard completed else { throw CocoaError(.fileWriteUnknown) }
        return date
    }
}
