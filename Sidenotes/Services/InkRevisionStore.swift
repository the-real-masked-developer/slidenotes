import Foundation
import CryptoKit
import PencilKit

/// Révisions immuables d'encre, désignées par leur SHA-256 complet.
/// Le fichier de page existant est le pointeur de publication. Les anciens
/// clients gardent leur miroir .pk ; aucun fichier historique n'est supprimé.
enum InkRevisionStore {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func url(notebook: URL, hash: String) throws -> URL {
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw CocoaError(.fileReadCorruptFile) }
        return notebook.appendingPathComponent("ink-revisions", isDirectory: true)
            .appendingPathComponent(hash + ".pk")
    }

    /// Une même empreinte ne peut jamais être réaffectée à d'autres octets.
    static func publish(_ bytes: Data, notebook: URL, hash: String) throws {
        guard !bytes.isEmpty, digest(bytes) == hash else { throw CocoaError(.fileReadCorruptFile) }
        let target = try url(notebook: notebook, hash: hash)
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var failure: Error?
        var confirmed = false
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing,
                                        error: &coordinationError) { coordinated in
            do {
                if let existing = try CoordinatedPairJournal.readExisting(coordinated) {
                    guard existing == bytes else { throw CocoaError(.fileReadCorruptFile) }
                    // Réutilisation locale (undo) : renouveler le délai de
                    // conservation sans modifier les octets ni toucher iCloud.
                    if InkRevisionMaintenance.isPrivateNotebook(notebook) {
                        try fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: coordinated.path)
                    }
                } else {
                    try bytes.write(to: coordinated, options: .atomic)
                }
                confirmed = true
            } catch {
                if SyncIO.hasDownloadPlaceholder(at: coordinated) {
                    try? fm.startDownloadingUbiquitousItem(at: coordinated)
                }
                failure = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
        guard confirmed else { throw CocoaError(.fileWriteUnknown) }
    }

    static func decode(_ bytes: Data, legacyHash: String, snapshotHash: String) throws -> PKDrawing {
        let actual = digest(bytes)
        guard actual == snapshotHash, legacyHash.isEmpty || actual.hasPrefix(legacyHash),
              !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let drawing = try PKDrawing(data: bytes)
        guard !legacyHash.isEmpty || drawing.strokes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return drawing
    }

    /// Le miroir est généralement déjà présent et évite un accès de plus.
    /// Sinon seule la révision immuable désignée par la métadonnée est admise.
    static func committed(mirror: URL, legacyHash: String, snapshotHash: String) throws -> (bytes: Data, drawing: PKDrawing) {
        let revision = try url(notebook: mirror.deletingLastPathComponent(), hash: snapshotHash)
        if let bytes = try? Data(contentsOf: mirror),
           let drawing = try? decode(bytes, legacyHash: legacyHash, snapshotHash: snapshotHash) {
            return (bytes, drawing)
        }
        do {
            let bytes = try Data(contentsOf: revision)
            return (bytes, try decode(bytes, legacyHash: legacyHash, snapshotHash: snapshotHash))
        } catch {
            if SyncIO.hasDownloadPlaceholder(at: revision) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: revision)
            }
            throw error
        }
    }

    /// Une révision lisible via le blob ne donne pas le droit d'écraser
    /// un miroir concurrent qui pourrait être en cours de synchronisation.
    static func verifyMirror(_ bytes: Data?, page: StoredPage) throws -> PKDrawing {
        if let snapshot = page.inkSnapshotHash {
            guard let bytes else { throw CocoaError(.fileReadNoSuchFile) }
            return try decode(bytes, legacyHash: page.inkHash, snapshotHash: snapshot)
        }
        guard let bytes else {
            guard page.inkHash.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
            return PKDrawing()
        }
        return try SyncIO.verifiedDrawing(bytes, expectedHash: page.inkHash)
    }
}
