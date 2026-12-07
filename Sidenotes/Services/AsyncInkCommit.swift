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

/// Plan durable d'un lot de pages déjà existantes. Aucune référence UIKit ou
/// PencilKit ne traverse la frontière ; chaque page reçoit son propre reçu.
struct AsyncInkCommitPlan: Codable, Sendable {
    struct Page: Codable, Sendable {
        let id: UUID
        let baseRevision: String
        let baseInkHash: String
        let baseSnapshotHash: String?
        let ink: Data?
        let json: Data
        var baseJSON: Data? = nil
    }

    let notebook: URL
    let baseMetaRevision: String
    let metaJSON: Data
    let pages: [Page]
    var baseMetaJSON: Data? = nil

    enum Outcome: Sendable { case notStarted, interrupted, committed }
    struct Receipt: Sendable {
        let outcome: Outcome
        let pageDates: [UUID: Date]
        let completed: Set<UUID>
        let metaDate: Date?
    }

    private struct PreparedPage {
        let plan: Page
        let before: Data
        let candidate: StoredPage
        let oldInk: Data?
        let alreadyCommitted: Bool
    }

    static func journalURL(_ notebook: URL) -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent("PendingPageBatches", isDirectory: true)
            .appendingPathComponent(SyncIO.hash(Data(notebook.standardizedFileURL.path.utf8)) + ".batch")
    }

    static func hasPending(_ notebook: URL) -> Bool {
        FileManager.default.fileExists(atPath: journalURL(notebook).path)
    }

    /// Ne jamais laisser un lot partiel disparaître après interruption : le
    /// plan complet est enregistré avant toute modification d'une page.
    static func pendingPlan(_ notebook: URL) throws -> Self? {
        let url = journalURL(notebook)
        guard let bytes = try CoordinatedPairJournal.readExisting(url) else { return nil }
        let plan = try PropertyListDecoder().decode(Self.self, from: bytes)
        guard Self.sameNotebookLocation(plan.notebook, notebook) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return plan
    }

    /// URL égalité tient compte du marqueur de répertoire (slash final),
    /// contrairement à la clé du journal. Un aller-retour Codable peut le
    /// modifier. Comparer les chemins normalisés, sans accepter un autre hôte
    /// ni résoudre un lien symbolique vers un autre carnet.
    static func sameNotebookLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        guard lhs.isFileURL, rhs.isFileURL else { return false }
        let left = lhs.standardizedFileURL, right = rhs.standardizedFileURL
        return left.path == right.path && left.host == right.host
    }

    static func recover(_ notebook: URL) throws -> Bool {
        guard let plan = try pendingPlan(notebook) else { return false }
        let receipt = plan.execute(recovering: true)
        guard receipt.outcome == .committed else { throw CocoaError(.fileWriteUnknown) }
        return true
    }

    func run(beforePageWrite: ((UUID) throws -> Void)? = nil) -> Receipt {
        execute(recovering: false, beforePageWrite: beforePageWrite)
    }

    private func execute(recovering: Bool, beforePageWrite: ((UUID) throws -> Void)? = nil) -> Receipt {
        let journal = Self.journalURL(notebook)
        let metaURL = SyncIO.metaURL(notebook)
        var completed = Set<UUID>(), dates: [UUID: Date] = [:]
        var staged = recovering
        do {
            guard !pages.isEmpty, Set(pages.map(\.id)).count == pages.count,
                  recovering || !Self.hasPending(notebook),
                  NSFileVersion.unresolvedConflictVersionsOfItem(at: metaURL)?.isEmpty != false,
                  let metaBytes = try CoordinatedPairJournal.readExisting(metaURL) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let oldMeta = try JSONDecoder().decode(StoredNotebook.self, from: metaBytes)
            let nextMeta = try JSONDecoder().decode(StoredNotebook.self, from: metaJSON)
            let metaDone = recovering && oldMeta == nextMeta
            if !metaDone, let baseMetaJSON {
                guard oldMeta == (try JSONDecoder().decode(StoredNotebook.self, from: baseMetaJSON)) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            if !recovering, try PageWriteJournal.hasOutstanding(notebook) { throw CocoaError(.fileWriteUnknown) }
            guard (oldMeta.rev == baseMetaRevision || metaDone),
                  NotebookFormat.canWrite(stored: oldMeta.format),
                  oldMeta.id == nextMeta.id, oldMeta.pageOrder == nextMeta.pageOrder,
                  oldMeta.slides == nil, nextMeta.slides == nil else { throw CocoaError(.fileWriteUnknown) }
            // Prévalidation complète avant de publier la première page.
            var prepared: [PreparedPage] = []
            for item in pages {
                let url = SyncIO.pageURL(notebook, item.id)
                let mirror = notebook.appendingPathComponent(item.id.uuidString + "-drawing.pk")
                if recovering { try PageWriteJournal.recover(notebook: notebook, page: item.id) }
                guard !PageWriteJournal.hasPending(notebook: notebook, page: item.id),
                      oldMeta.pageOrder.contains(item.id),
                      let before = try CoordinatedPairJournal.readExisting(url) else { throw CocoaError(.fileReadNoSuchFile) }
                let old = try JSONDecoder().decode(StoredPage.self, from: before)
                let next = try JSONDecoder().decode(StoredPage.self, from: item.json)
                guard old.slide.id == item.id, next.slide.id == item.id else { throw CocoaError(.fileReadCorruptFile) }
                let done = recovering && old == next
                if !done, let baseJSON = item.baseJSON {
                    var normalized = old; normalized.slide = old.slide.aligningLecturePhotos()
                    guard normalized == (try JSONDecoder().decode(StoredPage.self, from: baseJSON)) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                guard done || (old.rev == item.baseRevision && old.inkHash == item.baseInkHash
                               && old.inkSnapshotHash == item.baseSnapshotHash) else { throw CocoaError(.fileWriteUnknown) }
                guard NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty != false,
                      NSFileVersion.unresolvedConflictVersionsOfItem(at: mirror)?.isEmpty != false else {
                    throw CocoaError(.fileWriteUnknown)
                }
                var previousInk: Data?
                if let ink = item.ink {
                    guard let hash = next.inkSnapshotHash else { throw CocoaError(.fileReadCorruptFile) }
                    _ = try InkRevisionStore.decode(ink, legacyHash: next.inkHash, snapshotHash: hash)
                    previousInk = try CoordinatedPairJournal.readExisting(mirror)
                    let drawing = try InkRevisionStore.verifyMirror(previousInk, page: old)
                    if old.inkHash.isEmpty, old.inkSnapshotHash == nil, !drawing.strokes.isEmpty {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                } else {
                    guard next.inkHash == old.inkHash, next.inkSnapshotHash == old.inkSnapshotHash else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                prepared.append(PreparedPage(plan: item, before: before, candidate: next, oldInk: previousInk, alreadyCommitted: done))
            }
            if !recovering {
                let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
                try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoder.encode(self).write(to: journal, options: .atomic)
                staged = true
            }
            for item in prepared {
                let id = item.plan.id
                if !item.alreadyCommitted {
                    try beforePageWrite?(id)
                    if let ink = item.plan.ink {
                        dates[id] = try PageWriteJournal.commit(notebook: notebook, page: id,
                            beforeInk: item.oldInk, beforePage: item.before, afterInk: ink, afterPage: item.candidate)
                    } else {
                        dates[id] = try Self.compareAndPublish(item.plan.json, expected: item.before, at: SyncIO.pageURL(notebook, id))
                    }
                }
                completed.insert(id)
            }
            let date = metaDone ? nil : try Self.compareAndPublish(metaJSON, expected: metaBytes, at: metaURL)
            try FileManager.default.removeItem(at: journal)
            return Receipt(outcome: .committed, pageDates: dates, completed: completed, metaDate: date)
        } catch {
            return Receipt(outcome: staged ? .interrupted : .notStarted,
                           pageDates: dates, completed: completed, metaDate: nil)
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
