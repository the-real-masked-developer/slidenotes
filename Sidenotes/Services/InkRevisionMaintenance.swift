import Foundation
import PencilKit

/// Maintenance opportuniste, uniquement après un lot confirmé sur la file I/O.
/// Jamais de suppression d'un objet partagé : un appareil hors ligne peut
/// encore publier une ancienne référence. L'éviction iCloud est réversible.
enum InkRevisionMaintenance {
    struct Ledger: Codable {
        var lastAttempt: Date?
        var unreferencedSince: [String: Date] = [:]
    }

    struct Result: Sendable { var removed = 0; var evicted = 0; var blocked = false }

    static var localLibraryRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library", isDirectory: true)
    }

    static func isPrivateNotebook(_ notebook: URL, root: URL = localLibraryRoot) -> Bool {
        let standardized = notebook.standardizedFileURL
        return (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
            && (try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
            && UUID(uuidString: standardized.lastPathComponent) != nil
            && standardized.deletingLastPathComponent().path == root.standardizedFileURL.path
            && standardized.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath()
                .appendingPathComponent(standardized.lastPathComponent).path
            && !FileManager.default.isUbiquitousItem(at: notebook)
    }

    private static func ledgerURL(_ notebook: URL) -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent("InkRevisionMaintenance", isDirectory: true)
            .appendingPathComponent(SyncIO.hash(Data(notebook.standardizedFileURL.path.utf8)) + ".plist")
    }

    static func runIfDue(notebook: URL, protect: Set<String>, now: Date = .now) {
        let fm = FileManager.default, url = ledgerURL(notebook)
        var ledger: Ledger
        do {
            if let data = try CoordinatedPairJournal.readExisting(url) {
                ledger = try PropertyListDecoder().decode(Ledger.self, from: data)
            } else { ledger = Ledger() }
            if let last = ledger.lastAttempt,
               now.timeIntervalSince(last) < RevisionRetentionPolicy.interval { return }
            ledger.lastAttempt = now
            // Enregistrer l'échéance avant le scan : pas de boucle agressive
            // si un fournisseur est inaccessible ou une maintenance échoue.
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(ledger).write(to: url, options: .atomic)
            _ = try collect(notebook: notebook, localRoot: localLibraryRoot, protect: protect, now: now, ledger: &ledger)
            try PropertyListEncoder().encode(ledger).write(to: url, options: .atomic)
        } catch { /* maintenance non essentielle : aucune donnée utilisateur modifiée en compensation */ }
    }

    /// Une lecture exhaustive des références est obligatoire, y compris les
    /// pages orphelines. Les conflits et le moindre doute bloquent le ramassage.
    static func references(notebook: URL) throws -> Set<String> {
        let fm = FileManager.default
        guard !AsyncInkCommitPlan.hasPending(notebook), try !PageWriteJournal.hasOutstanding(notebook),
              !fm.fileExists(atPath: notebook.appendingPathComponent("conflict-recovery").path)
        else { throw CocoaError(.fileReadUnknown) }
        let metaURL = SyncIO.metaURL(notebook)
        let pageDirectory = SyncIO.pagesDir(notebook)
        guard try pageDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try metaURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              NSFileVersion.otherVersionsOfItem(at: metaURL)?.isEmpty != false,
              NSFileVersion.unresolvedConflictVersionsOfItem(at: metaURL)?.isEmpty != false,
              let meta = SyncIO.read(StoredNotebook.self, at: metaURL),
              meta.id == UUID(uuidString: notebook.lastPathComponent),
              NotebookFormat.canWrite(stored: meta.format), meta.slides == nil
        else { throw CocoaError(.fileReadUnknown) }
        let urls = try fm.contentsOfDirectory(at: pageDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        var ids = Set<UUID>(), hashes = Set<String>()
        for url in urls {
            let resource = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard url.pathExtension == "json", resource.isRegularFile == true, resource.isSymbolicLink == false,
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  NSFileVersion.otherVersionsOfItem(at: url)?.isEmpty != false,
                  NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty != false,
                  let record = SyncIO.read(StoredPage.self, at: url), record.slide.id == id,
                  ids.insert(id).inserted else { throw CocoaError(.fileReadCorruptFile) }
            let mirror = notebook.appendingPathComponent(id.uuidString + "-drawing.pk")
            guard NSFileVersion.otherVersionsOfItem(at: mirror)?.isEmpty != false,
                  NSFileVersion.unresolvedConflictVersionsOfItem(at: mirror)?.isEmpty != false else {
                throw CocoaError(.fileReadUnknown)
            }
            if let hash = record.inkSnapshotHash {
                _ = try InkRevisionStore.url(notebook: notebook, hash: hash)
                hashes.insert(hash)
            }
        }
        guard Set(meta.pageOrder).isSubset(of: ids), Set(meta.pageOrder).count == meta.pageOrder.count else {
            throw CocoaError(.fileReadUnknown)
        }
        return hashes
    }

    static func collect(notebook: URL, localRoot: URL, protect: Set<String>, now: Date,
                        ledger: inout Ledger) throws -> Result {
        let fm = FileManager.default, dir = notebook.appendingPathComponent("ink-revisions", isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else { return Result() }
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            return Result(blocked: true)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))
        var candidates: [(URL, String, Date)] = []
        for url in urls {
            let hash = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "pk", (try? InkRevisionStore.url(notebook: notebook, hash: hash)) != nil else { continue }
            let v = try url.resourceValues(forKeys: keys)
            guard v.isRegularFile == true, v.isSymbolicLink == false,
                  let date = v.contentModificationDate, RevisionRetentionPolicy.oldEnough(modified: date, now: now)
            else { continue }
            candidates.append((url, hash, date))
        }
        guard !candidates.isEmpty else { ledger.unreferencedSince = [:]; return Result() }
        let live: Set<String>
        do { live = try references(notebook: notebook).union(protect) }
        catch { ledger.unreferencedSince = [:]; return Result(blocked: true) }
        let local = isPrivateNotebook(notebook, root: localRoot)
        let eligible = candidates.filter { !live.contains($0.1) }
        let names = Set(eligible.map { $0.1 })
        ledger.unreferencedSince = ledger.unreferencedSince.filter { names.contains($0.key) }
        var result = Result(), attempts = 0
        for (url, hash, date) in eligible.sorted(by: { $0.2 < $1.2 }) {
            if local {
                let since = ledger.unreferencedSince[hash]
                if since == nil { ledger.unreferencedSince[hash] = now }
                guard attempts < RevisionRetentionPolicy.maxActions,
                      RevisionRetentionPolicy.removableLocal(modified: date, firstUnreferenced: since, now: now)
                else { continue }
                attempts += 1
                // Le worker est sérialisé avec les commandes de persistance.
                // Revalider le fichier exact sous coordination avant suppression.
                var error: NSError?, removed = false
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { item in
                    do {
                        let v = try item.resourceValues(forKeys: keys)
                        guard v.isRegularFile == true, v.isSymbolicLink == false,
                              v.contentModificationDate == date,
                              !fm.isUbiquitousItem(at: item),
                              NSFileVersion.otherVersionsOfItem(at: item)?.isEmpty != false,
                              NSFileVersion.unresolvedConflictVersionsOfItem(at: item)?.isEmpty != false
                        else { return }
                        let bytes = try Data(contentsOf: item)
                        guard InkRevisionStore.digest(bytes) == hash else { return }
                        _ = try PKDrawing(data: bytes)
                        try fm.removeItem(at: item)
                        removed = true
                    } catch { /* conserver le fichier douteux */ }
                }
                if error == nil && removed { result.removed += 1; ledger.unreferencedSince[hash] = nil }
            } else {
                // Aucun removeItem sur une bibliothèque externe. Si le
                // fournisseur ne sait pas prouver l'upload, ne rien faire.
                guard attempts < RevisionRetentionPolicy.maxActions,
                      fm.isUbiquitousItem(at: url) else { continue }
                let v = try url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
                    .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey])
                guard RevisionRetentionPolicy.evictableCloud(uploaded: v.ubiquitousItemIsUploaded == true,
                    uploading: v.ubiquitousItemIsUploading != false, conflict: v.ubiquitousItemHasUnresolvedConflicts != false,
                    current: v.ubiquitousItemDownloadingStatus == .current),
                    NSFileVersion.otherVersionsOfItem(at: url)?.isEmpty != false else { continue }
                attempts += 1
                do { try fm.evictUbiquitousItem(at: url); result.evicted += 1 }
                catch { /* fournisseur non compatible ou fichier occupé : aucun effacement */ }
            }
        }
        if !local { ledger.unreferencedSince = [:] }
        return result
    }
}
