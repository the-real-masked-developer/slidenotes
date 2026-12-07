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

    static func commit(_ record: Record, ink: URL, page: URL, journal: URL,
                       afterInkWrite: () throws -> Void = {}) throws {
        guard try readExisting(journal) == nil else { throw CocoaError(.fileWriteUnknown) }
        try apply(record, ink: ink, page: page, journal: journal, stage: true, afterInkWrite: afterInkWrite)
    }

    static func recover(_ record: Record, ink: URL, page: URL, journal: URL) throws {
        try apply(record, ink: ink, page: page, journal: journal, stage: false, afterInkWrite: {})
    }

    private static func apply(_ record: Record, ink: URL, page: URL, journal: URL, stage: Bool,
                              afterInkWrite: () throws -> Void) throws {
        let fm = FileManager.default
        var coordinationError: NSError?
        var failure: Error?
        var completed = false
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
                    try JSONEncoder().encode(record).write(to: journal, options: .atomic)
                }
                // Le journal existe avant de toucher l'encre. Une interruption
                // entre les deux fichiers laisse une paire réparable.
                if !afterInk { try record.afterInk.write(to: inkURL, options: .atomic) }
                try afterInkWrite()
                if !afterPage { try record.afterPage.write(to: pageURL, options: .atomic) }
                completed = true
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
        guard completed else { throw CocoaError(.fileWriteUnknown) }
        // Un journal impossible à retirer reste idempotent et sera rejoué.
        try fm.removeItem(at: journal)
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
        directory(notebook).appendingPathComponent(page.uuidString + ".json")
    }

    private static func inkURL(_ notebook: URL, _ page: UUID) -> URL {
        notebook.appendingPathComponent(page.uuidString + "-drawing.pk")
    }

    static func commit(notebook: URL, page: UUID, beforeInk: Data?, beforePage: Data,
                       afterInk: Data, afterPage: StoredPage) throws {
        guard afterPage.slide.id == page else { throw CocoaError(.fileWriteUnknown) }
        let record = CoordinatedPairJournal.Record(beforeInk: beforeInk, beforePage: beforePage,
            afterInk: afterInk, afterPage: try JSONEncoder().encode(afterPage))
        try CoordinatedPairJournal.commit(record, ink: inkURL(notebook, page),
            page: SyncIO.pageURL(notebook, page), journal: location(notebook, page))
    }

    static func recover(notebook: URL, page: UUID) throws {
        let url = location(notebook, page)
        guard let bytes = try CoordinatedPairJournal.readExisting(url) else { return }
        let record = try JSONDecoder().decode(CoordinatedPairJournal.Record.self, from: bytes)
        let before = try JSONDecoder().decode(StoredPage.self, from: record.beforePage)
        let after = try JSONDecoder().decode(StoredPage.self, from: record.afterPage)
        guard before.slide.id == page, after.slide.id == page else { throw CocoaError(.fileReadCorruptFile) }
        let drawing = try SyncIO.verifiedDrawing(record.afterInk, expectedHash: after.inkHash)
        guard !after.inkHash.isEmpty || drawing.strokes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try CoordinatedPairJournal.recover(record, ink: inkURL(notebook, page),
            page: SyncIO.pageURL(notebook, page), journal: url)
    }

    static func recoverNotebook(_ notebook: URL) throws {
        let dir = directory(notebook)
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) }
        catch {
            let code = (error as? CocoaError)?.code
            if code == .fileReadNoSuchFile || code == .fileNoSuchFile { return }
            throw error
        }
        for file in files where file.pathExtension == "json" {
            guard let page = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try recover(notebook: notebook, page: page)
        }
    }
}
