import UIKit
import Observation

/// Sauvegarde automatique de chaque cahier en .slidenotes, quelques secondes après chaque modification.
/// • Par défaut : Fichiers › Sur mon iPhone › SlideScan › Sauvegardes (supprimé si l'app est supprimée).
/// • Recommandé : un dossier choisi hors de l'app (iCloud Drive, « Sur mon iPhone »…) qui survit à tout.
/// Chaque cahier garde 2 versions : la dernière et la précédente.
@MainActor @Observable
final class BackupManager {
    static let shared = BackupManager()
    static let enabledKey = "autoBackupEnabled"
    private static let bookmarkKey = "backupFolderBookmark"
    private static let delay: Duration = .seconds(8)

    @ObservationIgnored weak var store: LibraryStore?
    private(set) var lastBackup: Date?
    private(set) var lastError: String?
    private(set) var isRunning = false
    @ObservationIgnored private var pending: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var updateSnapshotRunning = false
    private var folderVersion = 0   // force le rafraîchissement de l'affichage du dossier

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Dossier interne, visible dans l'app Fichiers.
    var internalFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sauvegardes", isDirectory: true)
    }

    /// Dossier choisi par l'utilisateur (signet de sécurité), s'il existe encore.
    private var externalFolder: URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey) }
        }
        return url
    }

    var usesExternalFolder: Bool { _ = folderVersion; return externalFolder != nil }
    private func backupDestination(_ selected: URL) -> URL {
        let source = StorageManager.shared.root.standardizedFileURL.resolvingSymlinksInPath()
        let chosen = selected.standardizedFileURL.resolvingSymlinksInPath()
        let isNotebookFolder = chosen.deletingLastPathComponent().path == source.path
            && UUID(uuidString: chosen.lastPathComponent) != nil
        return chosen.path == source.path || isNotebookFolder
            ? selected.appendingPathComponent("Sauvegardes", isDirectory: true) : selected
    }
    var folderDescription: String {
        _ = folderVersion
        if let external = externalFolder {
            let folder = backupDestination(external)
            return folder.path == external.path ? external.lastPathComponent : external.lastPathComponent + " › Sauvegardes"
        }
        return UserDefaults.standard.data(forKey: Self.bookmarkKey) == nil ? "Sur mon iPhone › SlideScan › Sauvegardes" : "Dossier à reconnecter"
    }

    func setExternalFolder(_ url: URL) throws {
        guard !isRunning, !updateSnapshotRunning else { throw CocoaError(.fileWriteUnknown) }
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        try FileManager.default.createDirectory(at: backupDestination(url), withIntermediateDirectories: true)
        let data = try url.bookmarkData()
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        folderVersion += 1
        lastError = nil
        Task { await backupAll() }
    }

    func useInternalFolder() {
        guard !isRunning, !updateSnapshotRunning else { return }
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        folderVersion += 1
        Task { await backupAll() }
    }

    // MARK: Planification

    func schedule(_ docID: UUID) {
        guard isEnabled else { return }
        pending[docID]?.cancel()
        pending[docID] = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            await self?.backup(docID)
        }
    }

    /// À l'entrée en arrière-plan : on écrit tout de suite ce qui attendait.
    func flush() {
        let ids = Array(pending.keys)
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        guard !ids.isEmpty else { return }
        let bg = UIApplication.shared.beginBackgroundTask(withName: "SlideScan backup")
        Task {
            for id in ids { await backup(id) }
            UIApplication.shared.endBackgroundTask(bg)
        }
    }

    func backupAll() async {
        guard let store, !isRunning, !updateSnapshotRunning else { return }
        isRunning = true
        defer { isRunning = false }
        var failures: [String] = []
        let ids = store.documents.map(\.id)
        for id in ids {
            pending[id]?.cancel()
            pending[id] = nil
            await performBackup(id)
            if let lastError { failures.append(lastError) }
        }
        if !failures.isEmpty { lastError = failures.joined(separator: "\n") }
        else if ids.isEmpty { lastError = "Aucun carnet à sauvegarder." }
    }


    /// Snapshot indépendant : ne fait pas tourner les deux sauvegardes courantes.
    /// Une erreur bloque l'ouverture de SideStore.
    func backupBeforeUpdate() async throws {
        guard !updateSnapshotRunning, !isRunning, let store, store.openNotebookID == nil else {
            throw NSError(domain: "SlideNotes.Update", code: 5, userInfo: [NSLocalizedDescriptionKey: "Ferme le carnet et attends la fin des sauvegardes en cours."])
        }
        updateSnapshotRunning = true
        defer { updateSnapshotRunning = false }
        guard let external = externalFolder, external.startAccessingSecurityScopedResource() else {
            throw NSError(domain: "SlideNotes.Update", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Choisis un dossier de sauvegarde hors de l’app dans Réglages."
            ])
        }
        defer { external.stopAccessingSecurityScopedResource() }
        let root = store.root
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        let target = external.standardizedFileURL.resolvingSymlinksInPath().path
        let source = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard target != home, !target.hasPrefix(home + "/"),
              target != source, !target.hasPrefix(source + "/") else {
            throw NSError(domain: "SlideNotes.Update", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Choisis un dossier extérieur à l’app et distinct de la bibliothèque."
            ])
        }
        guard !store.hasPendingWrites else { throw CocoaError(.fileWriteUnknown) }
        guard !StorageManager.shared.needsReconnect else {
            throw NSError(domain: "SlideNotes.Update", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Reconnecte la bibliothèque avant la sauvegarde."
            ])
        }
        SettingsMirror.save()
        let snapshot = external.appendingPathComponent("SlideNotes avant mise à jour - \(UUID().uuidString)", isDirectory: true)
        let count = store.documents.count
        let expected = store.documents.map(\.id)
        let paths = store.paths
        let requiredMedia = store.documents.flatMap { doc in
            doc.slides.flatMap { slide -> [URL] in
                var urls: [URL] = slide.hasPhoto ? [paths.cropped(doc.id, slide.id)] : []
                if slide.isPDF { urls.append(paths.pdfPage(doc.id, slide.id)) }
                urls += slide.blocks.filter { $0.kind == .image }.map { paths.blockImage(doc.id, $0.id) }
                urls += slide.images.map { paths.pageImage(doc.id, $0.id) }
                urls += slide.photos.map { paths.photoCropped(doc.id, $0.id) }
                return urls
            }
        }.map { String($0.path.dropFirst(root.path.count + 1)) }
        isRunning = true
        defer { isRunning = false }
        try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var coordinatorError: NSError?
            var operationError: Error?
            NSFileCoordinator().coordinate(readingItemAt: root, options: [], writingItemAt: snapshot, options: [], error: &coordinatorError) { from, to in
                do {
                    let keys: [URLResourceKey] = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
                    var enumerationError: Error?
                    guard let items = fm.enumerator(at: from, includingPropertiesForKeys: keys, errorHandler: { _, error in enumerationError = error; return false }) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    var files: [(String, Int)] = []
                    for case let file as URL in items {
                        let values = try file.resourceValues(forKeys: Set(keys))
                        guard values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
                        if file.pathExtension == "icloud" ||
                            (values.isRegularFile == true && values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current &&
                             values.ubiquitousItemDownloadingStatus != .downloaded) {
                            let downloadURL = file.pathExtension == "icloud"
                                ? file.deletingLastPathComponent().appendingPathComponent(String(file.deletingPathExtension().lastPathComponent.dropFirst()))
                                : file
                            try? fm.startDownloadingUbiquitousItem(at: downloadURL)
                            throw NSError(domain: "SlideNotes.Update", code: 4, userInfo: [
                                NSLocalizedDescriptionKey: "Des fichiers iCloud ne sont pas téléchargés. Attends leur synchronisation puis réessaie."
                            ])
                        }
                        if values.isRegularFile == true, let size = values.fileSize {
                            files.append((String(file.path.dropFirst(from.path.count + 1)), size))
                        }
                    }
                    if let enumerationError { throw enumerationError }
                    for id in expected {
                        let meta = from.appendingPathComponent(id.uuidString).appendingPathComponent("document.json")
                        guard fm.fileExists(atPath: meta.path) else { throw CocoaError(.fileNoSuchFile) }
                    }
                    for path in requiredMedia {
                        let media = from.appendingPathComponent(path)
                        let size = try media.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    }
                    try fm.copyItem(at: from, to: to)
                    for (path, size) in files {
                        let copied = try to.appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey])
                        guard copied.fileSize == size else { throw CocoaError(.fileReadCorruptFile) }
                    }
                    let message = "Sauvegarde de la bibliothèque SlideNotes : \(count) cahier(s).\nPour restaurer, renomme ce dossier en SlideScan Library, puis choisis-le dans Réglages › Bibliothèque. Les clés API ne sont pas exportées."
                    try Data(message.utf8).write(to: to.appendingPathComponent("RESTAURATION.txt"), options: .atomic)
                } catch {
                    operationError = error
                    try? fm.removeItem(at: to)
                }
            }
            if let error = coordinatorError { throw error }
            if let error = operationError { throw error }
        }.value
        lastBackup = .now
        lastError = nil
    }

    // MARK: Écriture

    func backup(_ docID: UUID) async {
        pending[docID] = nil
        guard isEnabled else { return }
        if isRunning || updateSnapshotRunning { schedule(docID); return }
        isRunning = true
        defer { isRunning = false }
        await performBackup(docID)
    }

    private func performBackup(_ docID: UUID) async {
        guard let store, let doc = store.document(docID) else { return }
        do {
            let data = try await store.archiveData(docID)
            let external = externalFolder
            if UserDefaults.standard.data(forKey: Self.bookmarkKey) != nil, external == nil { throw CocoaError(.fileReadNoPermission) }
            let folder = external.map(backupDestination) ?? internalFolder
            // Identifiant complet : aucun risque de rotation d'un autre carnet par collision de préfixe.
            let tag = "[\(docID.uuidString)]"
            let safeTitle = doc.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            let name = "\(safeTitle) \(tag)"

            try await Task.detached(priority: .utility) {
                let scoped = external?.startAccessingSecurityScopedResource() ?? false
                defer { if scoped { external?.stopAccessingSecurityScopedResource() } }
                guard external == nil || scoped else { throw CocoaError(.fileWriteNoPermission) }
                try Self.write(data, folder: folder, name: name, tag: tag)
            }.value
            lastBackup = .now
            lastError = nil
        } catch {
            lastError = "Sauvegarde impossible : \(error.localizedDescription). Choisis à nouveau le dossier dans Réglages."
        }
    }

    /// Écrit « Titre [id].slidenotes » et conserve l'ancienne version en « Titre [id] (précédent).slidenotes ».
    /// Le repère [id] évite les doublons quand le cahier est renommé.
    nonisolated private static func write(_ data: Data, folder: URL, name: String, tag: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(name).slidenotes")
        let previous = folder.appendingPathComponent("\(name) (précédent).slidenotes")

        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordError) { dir in
            do {
                let existing = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                let mine = existing.filter {
                    let name = $0.deletingPathExtension().lastPathComponent
                    return $0.pathExtension == "slidenotes" && (name.hasSuffix(tag) || name.hasSuffix(tag + " (précédent)"))
                }
                let current = mine.first { !$0.deletingPathExtension().lastPathComponent.hasSuffix(tag + " (précédent)") }
                // Préparer la nouvelle archive et la précédente avant de remplacer la version actuelle.
                let temporary = dir.appendingPathComponent(".backup-" + UUID().uuidString)
                defer { try? fm.removeItem(at: temporary) }
                try data.write(to: temporary, options: .atomic)
                if let current {
                    let prior = dir.appendingPathComponent(".backup-previous-" + UUID().uuidString)
                    defer { try? fm.removeItem(at: prior) }
                    try fm.copyItem(at: current, to: prior)
                    if fm.fileExists(atPath: previous.path) { _ = try fm.replaceItemAt(previous, withItemAt: prior) }
                    else { try fm.moveItem(at: prior, to: previous) }
                }
                if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: temporary) }
                else { try fm.moveItem(at: temporary, to: target) }
                // Aucun ancien fichier n'est supprimé avant le succès de la nouvelle archive.
                for old in mine where old != target && old != previous { try? fm.removeItem(at: old) }
            } catch {
                writeError = error
            }
        }
        if let e = coordError ?? writeError { throw e }
    }
}
