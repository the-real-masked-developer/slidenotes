import Foundation
import PencilKit

/// Journal de reprise local (non synchronisé) d'une paire encre/métadonnées.
/// Les deux versions sont conservées avant la première écriture. Une version
/// concurrente inconnue bloque la reprise : aucun rollback destructif.
enum CoordinatedPairJournal {
    struct Record: Codable {
        let beforeInk: Data?
        let beforePage: Data
        let afterInk: Data
        let afterPage: Data
    }

    /// Ne pas confondre un téléchargement différé avec un fichier absent.
    static func readExisting(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch {
            let code = (error as? CocoaError)?.code
            let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
            guard (code == .fileReadNoSuchFile || code == .fileNoSuchFile),
                  !FileManager.default.fileExists(atPath: placeholder.path) else { throw error }
            return nil
        }
    }

    static func decode(_ data: Data) throws -> Record {
        if let value = try? PropertyListDecoder().decode(Record.self, from: data) { return value }
        return try JSONDecoder().decode(Record.self, from: data)
    }

    @discardableResult
    static func commit(_ record: Record, ink: URL, page: URL, journal: URL,
                       afterInkWrite: () throws -> Void = {}) throws -> Date? {
        guard try readExisting(journal) == nil else { throw CocoaError(.fileWriteUnknown) }
        return try apply(record, ink: ink, page: page, journal: journal, stage: true, afterInkWrite: afterInkWrite)
    }

    @discardableResult
    static func recover(_ record: Record, ink: URL, page: URL, journal: URL) throws -> Date? {
        try apply(record, ink: ink, page: page, journal: journal, stage: false, afterInkWrite: {})
    }

    private static func apply(_ record: Record, ink: URL, page: URL, journal: URL, stage: Bool,
                              afterInkWrite: () throws -> Void) throws -> Date? {
        let fm = FileManager.default
        var coordinationError: NSError?
        var failure: Error?
        var completed = false
        var writtenDate: Date?
        // Une seule coordination locale des deux destinations, sans coordination imbriquée.
        NSFileCoordinator().coordinate(writingItemAt: ink, options: .forReplacing,
                                        writingItemAt: page, options: .forReplacing,
                                        error: &coordinationError) { inkURL, pageURL in
            do {
                let currentInk = try readExisting(inkURL)
                let currentPage = try readExisting(pageURL)
                let beforeInk = currentInk == record.beforeInk
                let beforePage = currentPage == record.beforePage
                let afterInk = currentInk == record.afterInk
                let afterPage = currentPage == record.afterPage
                guard stage ? (beforeInk && beforePage) : ((beforeInk || afterInk) && (beforePage || afterPage))
                else { throw CocoaError(.fileWriteUnknown) }

                if stage {
                    try fm.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary // pas de Base64 pour les octets d'encre
                    try encoder.encode(record).write(to: journal, options: .atomic)
                }
                // Le journal existe avant de toucher l'encre. Une interruption
                // entre les deux fichiers laisse une paire réparable.
                if !afterInk { try record.afterInk.write(to: inkURL, options: .atomic) }
                try afterInkWrite()
                if !afterPage { try record.afterPage.write(to: pageURL, options: .atomic) }
                writtenDate = try? pageURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                completed = true
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
        guard completed else { throw CocoaError(.fileWriteUnknown) }
        // Un journal impossible à retirer reste idempotent et sera rejoué.
        try fm.removeItem(at: journal)
        return writtenDate
    }
}

/// Adaptateur du format existant. Les fichiers .pk et .json restent inchangés.
/// Le journal local ne traverse pas iCloud et n'est pas une transaction distribuée.
enum PageWriteJournal {
    private static func directory(_ notebook: URL) -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let key = SyncIO.hash(Data(notebook.standardizedFileURL.path.utf8))
        return root.appendingPathComponent("PendingPageWrites", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    private static func location(_ notebook: URL, _ page: UUID) -> URL {
        directory(notebook).appendingPathComponent(page.uuidString + ".journal")
    }

    private static func inkURL(_ notebook: URL, _ page: UUID) -> URL {
        notebook.appendingPathComponent(page.uuidString + "-drawing.pk")
    }

    @discardableResult
    static func commit(notebook: URL, page: UUID, beforeInk: Data?, beforePage: Data,
                       afterInk: Data, afterPage: StoredPage) throws -> Date? {
        guard afterPage.slide.id == page else { throw CocoaError(.fileWriteUnknown) }
        if let snapshot = afterPage.inkSnapshotHash {
            _ = try InkRevisionStore.decode(afterInk, legacyHash: afterPage.inkHash, snapshotHash: snapshot)
            try InkRevisionStore.publish(afterInk, notebook: notebook, hash: snapshot)
        }
        let record = CoordinatedPairJournal.Record(beforeInk: beforeInk, beforePage: beforePage,
            afterInk: afterInk, afterPage: try JSONEncoder().encode(afterPage))
        return try CoordinatedPairJournal.commit(record, ink: inkURL(notebook, page),
            page: SyncIO.pageURL(notebook, page), journal: location(notebook, page))
    }

    @discardableResult
    static func recover(notebook: URL, page: UUID) throws -> Bool {
        let modern = location(notebook, page)
        let legacy = directory(notebook).appendingPathComponent(page.uuidString + ".json")
        let current = try CoordinatedPairJournal.readExisting(modern)
        let old = try CoordinatedPairJournal.readExisting(legacy)
        guard current == nil || old == nil else { throw CocoaError(.fileReadCorruptFile) }
        guard let bytes = current ?? old else { return false }
        let url = current != nil ? modern : legacy
        let record = try CoordinatedPairJournal.decode(bytes)
        let before = try JSONDecoder().decode(StoredPage.self, from: record.beforePage)
        let after = try JSONDecoder().decode(StoredPage.self, from: record.afterPage)
        guard before.slide.id == page, after.slide.id == page else { throw CocoaError(.fileReadCorruptFile) }
        let drawing = try SyncIO.verifiedDrawing(record.afterInk, expectedHash: after.inkHash)
        guard !after.inkHash.isEmpty || drawing.strokes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if let snapshot = after.inkSnapshotHash {
            _ = try InkRevisionStore.decode(record.afterInk, legacyHash: after.inkHash, snapshotHash: snapshot)
            try InkRevisionStore.publish(record.afterInk, notebook: notebook, hash: snapshot)
        }
        try CoordinatedPairJournal.recover(record, ink: inkURL(notebook, page),
            page: SyncIO.pageURL(notebook, page), journal: url)
        return true
    }

    static func hasPending(notebook: URL, page: UUID) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: location(notebook, page).path)
            || fm.fileExists(atPath: directory(notebook).appendingPathComponent(page.uuidString + ".json").path)
    }

    static func hasOutstanding(_ notebook: URL) throws -> Bool {
        let dir = directory(notebook)
        do { return !(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)).isEmpty }
        catch {
            let code = (error as? CocoaError)?.code
            if code == .fileReadNoSuchFile || code == .fileNoSuchFile { return false }
            throw error
        }
    }

    static func hasDirectory(_ notebook: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory(notebook).path)
    }

    @discardableResult
    static func recoverNotebook(_ notebook: URL) throws -> Bool {
        let dir = directory(notebook)
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) }
        catch {
            let code = (error as? CocoaError)?.code
            if code == .fileReadNoSuchFile || code == .fileNoSuchFile { return false }
            throw error
        }
        var recovered = false
        for file in files where ["journal", "json"].contains(file.pathExtension) {
            guard let page = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if try recover(notebook: notebook, page: page) { recovered = true }
        }
        return recovered
    }
}
