import UIKit
import Observation

/// Cycle unique par carnet : persistance du brouillon, puis archive automatique si nécessaire.
/// • Par défaut : Fichiers › Sur mon iPhone › Sidenotes › Sauvegardes (supprimé si l'app est supprimée).
/// • Recommandé : un dossier choisi hors de l'app (iCloud Drive, « Sur mon iPhone »…) qui survit à tout.
/// Chaque cahier garde 2 versions : la dernière et la précédente.
@MainActor @Observable
final class BackupManager {
    static let shared = BackupManager()
    static let enabledKey = "autoBackupEnabled"
    private static let bookmarkKey = "backupFolderBookmark"
    private static let pendingKey = "backup.pendingDocuments"

    @ObservationIgnored weak var store: LibraryStore?
    private(set) var lastBackup: Date?
    private(set) var lastError: String?
    private(set) var isRunning = false
    @ObservationIgnored private var pending: [UUID: Task<Void, Never>] = [:]
    private struct EditorFlush { let id: UUID; let action: () async -> Bool }
    @ObservationIgnored private var editorFlushes: [UUID: EditorFlush] = [:]
    @ObservationIgnored private var cycling = Set<UUID>()
    @ObservationIgnored private var revisions = BackupRevisions(
        pending: (UserDefaults.standard.stringArray(forKey: BackupManager.pendingKey) ?? []).compactMap(UUID.init(uuidString:))
    )
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private var flushRequested = false
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundID: UIBackgroundTaskIdentifier = .invalid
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
        BackupDestination.resolve(selected, library: StorageManager.shared.root)
    }
    var folderDescription: String {
        _ = folderVersion
        if let external = externalFolder {
            let folder = backupDestination(external)
            let parent = external.deletingLastPathComponent().lastPathComponent
            let name = parent.isEmpty ? external.lastPathComponent : parent + " › " + external.lastPathComponent
            return folder.path == external.path ? name : name + " › Sauvegardes"
        }
        return UserDefaults.standard.data(forKey: Self.bookmarkKey) == nil ? "Sur mon iPhone › Sidenotes › Sauvegardes" : "Dossier à reconnecter"
    }

    func setExternalFolder(_ url: URL) throws {
        guard !isRunning, !updateSnapshotRunning else { throw CocoaError(.fileWriteUnknown) }
        guard SecurityScope.begin(url) else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        try FileManager.default.createDirectory(at: backupDestination(url), withIntermediateDirectories: true)
        let data = try url.bookmarkData()
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        folderVersion += 1
        lastError = nil
        scheduleDestinationCopies()
    }

    func useInternalFolder() {
        guard !isRunning, !updateSnapshotRunning else { return }
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        folderVersion += 1
        scheduleDestinationCopies()
    }

    // MARK: Planification

    /// La file persistante survit à la suspension ou à la fermeture forcée.
    /// Les générations, elles, sont locales au processus.
    private func persistPendingIDs() {
        UserDefaults.standard.set(revisions.dirty.keys.map(\.uuidString).sorted(), forKey: Self.pendingKey)
    }

    /// Un changement de destination demande une copie des carnets, sans créer de sauvegarde manuelle.
    private func scheduleDestinationCopies() {
        for id in store?.documents.map(\.id) ?? [] { schedule(id) }
    }

    func schedule(_ docID: UUID) {
        let wasClean = revisions.dirty[docID] == nil
        revisions.markChanged(docID)
        if wasClean { persistPendingIDs() }
        arm(docID)
    }

    /// L'éditeur et les écritures techniques utilisent exactement le même échéancier.
    /// La fermeture est faible côté éditeur : aucune rétention du carnet fermé.
    func scheduleEditor(_ docID: UUID, flush: @escaping () async -> Bool) {
        editorFlushes[docID] = EditorFlush(id: UUID(), action: flush)
        arm(docID)
    }

    func editorSaved(_ docID: UUID) {
        editorFlushes[docID] = nil
        if !needsCycle(docID) {
            pending[docID]?.cancel()
            pending[docID] = nil
        }
    }

    private func needsCycle(_ docID: UUID) -> Bool {
        editorFlushes[docID] != nil || (isEnabled && revisions.dirty[docID] != nil)
    }

    private var pendingIDs: Set<UUID> {
        Set(editorFlushes.keys).union(isEnabled ? Set(revisions.dirty.keys) : [])
    }

    private func arm(_ docID: UUID, after delay: TimeInterval = SaveBatch.maxDelay) {
        guard foreground, needsCycle(docID), !cycling.contains(docID),
              pending[docID] == nil, store?.document(docID) != nil else { return }
        pending[docID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pending[docID] = nil
            await self.backup(docID)
        }
    }

    /// Transitions critiques : avancer l'échéance existante, sans créer un deuxième cycle.
    func requestImmediate(_ docID: UUID) {
        guard needsCycle(docID), !cycling.contains(docID) else { return }
        pending[docID]?.cancel()
        pending[docID] = nil
        arm(docID, after: 0)
    }

    func resumePending() {
        foreground = true
        for id in Array(pending.keys) where !needsCycle(id) {
            pending[id]?.cancel()
            pending[id] = nil
        }
        for id in pendingIDs { arm(id) }
    }

    private func cancelTimers() {
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }

    /// Appelé après la persistance du carnet, et par la scène racine.
    /// Les deux appels partagent une seule tâche et un seul bail système.
    func flush() {
        foreground = false
        cancelTimers()
        guard !pendingIDs.isEmpty, !flushRequested, flushTask == nil else { return }
        flushRequested = true
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Sidenotes backup") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushRequested = false
                self.flushTask?.cancel()
                self.endBackgroundLease()
            }
        }
        guard backgroundID != .invalid else {
            flushRequested = false
            return
        }
        startFlushIfPossible()
    }

    private func endBackgroundLease() {
        guard backgroundID != .invalid else { return }
        let id = backgroundID
        backgroundID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private func startFlushIfPossible() {
        guard flushRequested, flushTask == nil, !isRunning, !updateSnapshotRunning else { return }
        isRunning = true
        flushTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRunning = false
                self.flushRequested = false
                self.flushTask = nil
                self.endBackgroundLease()
                if self.foreground { self.resumePending() }
            }
            // Lire la file ici : le callback de la scène du carnet peut avoir
            // ajouté ses dernières modifications après le callback racine.
            for id in self.pendingIDs {
                guard !Task.isCancelled else { break }
                self.pending[id]?.cancel()
                self.pending[id] = nil
                _ = await self.runCycle(id)
            }
        }
    }

    /// Copie manuelle complète, indépendante : dossiers, carnets et réglages restaurables ensemble.
    func backupAll() async {
        do { try await backupLibrarySnapshot(beforeUpdate: false) }
        catch { lastError = "Sauvegarde impossible : " + error.localizedDescription }
    }

    @discardableResult
    func backupManually(_ docID: UUID) async -> Bool {
        guard !isRunning, !updateSnapshotRunning else {
            lastError = "Une sauvegarde est déjà en cours. Réessaie."
            return false
        }
        isRunning = true
        pending[docID]?.cancel()
        pending[docID] = nil
        defer { isRunning = false; startFlushIfPossible() }
        return await runCycle(docID, manual: true)
    }


    /// Snapshot indépendant : ne fait pas tourner les deux sauvegardes courantes.
    /// Une erreur bloque la préparation du lien de mise à jour dans l’app.
    func backupBeforeUpdate() async throws {
        try await backupLibrarySnapshot(beforeUpdate: true)
    }

    private func backupLibrarySnapshot(beforeUpdate: Bool) async throws {
        guard !updateSnapshotRunning, !isRunning, let store, store.openNotebookID == nil else {
            throw NSError(domain: "Sidenotes.Update", code: 5, userInfo: [NSLocalizedDescriptionKey: "Ferme le carnet et attends la fin des sauvegardes en cours."])
        }
        updateSnapshotRunning = true
        defer { updateSnapshotRunning = false; startFlushIfPossible() }
        let external = externalFolder
        let scoped = external.map(SecurityScope.begin) ?? false
        defer { if scoped { external?.stopAccessingSecurityScopedResource() } }
        guard (!beforeUpdate || external != nil), (external == nil || scoped),
              (external != nil || UserDefaults.standard.data(forKey: Self.bookmarkKey) == nil) else {
            throw NSError(domain: "Sidenotes.Update", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Choisis ou reconnecte un dossier de sauvegarde dans Réglages."
            ])
        }
        let destination = external.map(backupDestination) ?? internalFolder
        let root = store.root
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        let target = destination.standardizedFileURL.resolvingSymlinksInPath().path
        guard (!beforeUpdate || (target != home && !target.hasPrefix(home + "/"))),
              BackupDestination.isOutsideLibrary(destination, library: root) else {
            throw NSError(domain: "Sidenotes.Update", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Choisis un dossier de sauvegarde distinct de la bibliothèque (hors de l’app avant une mise à jour)."
            ])
        }
        guard !store.hasPendingWrites else { throw CocoaError(.fileWriteUnknown) }
        guard !StorageManager.shared.needsReconnect else {
            throw NSError(domain: "Sidenotes.Update", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Reconnecte la bibliothèque avant la sauvegarde."
            ])
        }
        SettingsMirror.save()
        let folder = beforeUpdate ? destination : destination.appendingPathComponent("Sauvegardes manuelles", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let date = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let prefix = beforeUpdate ? "Sidenotes avant mise à jour" : "Bibliothèque Sidenotes"
        let snapshot = folder.appendingPathComponent("\(prefix) - \(date) - \(UUID().uuidString)", isDirectory: true)
        let count = store.documents.count
        let expected = store.documents.map(\.id)
        let paths = store.paths
        let requiredMedia = store.documents.flatMap { doc in
            doc.slides.flatMap { slide -> [URL] in
                var urls: [URL] = slide.hasPhoto ? [paths.cropped(doc.id, slide.id), paths.original(doc.id, slide.id)] : []
                if slide.isPDF { urls.append(paths.pdfPage(doc.id, slide.id)) }
                urls += slide.blocks.filter { $0.kind == .image }.map { paths.blockImage(doc.id, $0.id) }
                urls += slide.images.map { paths.pageImage(doc.id, $0.id) }
                urls += slide.photos.flatMap { [paths.photoCropped(doc.id, $0.id), paths.photoOriginal(doc.id, $0.id)] }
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
                            throw NSError(domain: "Sidenotes.Update", code: 4, userInfo: [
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
                    let message = "Sauvegarde de la bibliothèque Sidenotes : \(count) cahier(s).\nPour restaurer, choisis ce dossier dans Réglages › Bibliothèque. Les clés API ne sont pas exportées."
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
        guard needsCycle(docID) else { return }
        if isRunning || updateSnapshotRunning { arm(docID, after: 5); return }
        isRunning = true
        defer { isRunning = false; startFlushIfPossible() }
        _ = await runCycle(docID)
    }

    /// Un seul cycle sérialise la persistance en mémoire et l'archive du même état.
    private func runCycle(_ docID: UUID, manual: Bool = false) async -> Bool {
        guard store?.document(docID) != nil, cycling.insert(docID).inserted else {
            if manual { lastError = "Carnet indisponible." }
            return false
        }
        var retry = SaveBatch.maxDelay
        defer {
            cycling.remove(docID)
            arm(docID, after: retry)
        }
        if let flush = editorFlushes[docID] {
            guard await flush.action() else {
                retry = SaveBatch.retryDelay
                if manual { lastError = "Enregistrement du carnet en attente. Réessaie après la fin du geste." }
                return false
            }
            if let current = editorFlushes[docID], current.id != flush.id {
                retry = SaveBatch.retryDelay
                return false
            }
            editorFlushes[docID] = nil
        }
        guard !Task.isCancelled else { return false }
        let captured = revisions.dirty[docID]
        guard manual || (isEnabled && captured != nil) else { return true }
        if await performBackup(docID, revision: captured, manual: manual) {
            // Une copie manuelle ne remplace jamais la génération de rotation automatique.
            if !manual, revisions.markSaved(docID, revision: captured), captured != nil {
                persistPendingIDs()
            }
            return true
        }
        if manual, lastError == nil {
            lastError = "Le carnet a changé pendant la sauvegarde. Réessaie."
        }
        return false
    }

    private func performBackup(_ docID: UUID, revision: UInt64?, manual: Bool) async -> Bool {
        guard let store, let doc = store.document(docID) else { return false }
        do {
            try Task.checkCancellation()
            let data = try await store.archiveData(docID)
            try Task.checkCancellation()
            // Ne pas remplacer une archive valide par un assemblage de
            // fichiers lus pendant une nouvelle persistance.
            guard revisions.dirty[docID] == revision, !store.hasPendingWrites(for: docID) else {
                lastError = nil
                return false
            }
            let external = externalFolder
            if UserDefaults.standard.data(forKey: Self.bookmarkKey) != nil, external == nil { throw CocoaError(.fileReadNoPermission) }
            let folder = external.map(backupDestination) ?? internalFolder
            // Identifiant complet : aucun risque de rotation d'un autre carnet par collision de préfixe.
            let tag = "[\(docID.uuidString)]"
            let safeTitle = doc.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            let name = "\(safeTitle) \(tag)"

            try await Task.detached(priority: .utility) {
                let scoped = external.map(SecurityScope.begin) ?? false
                defer { if scoped { external?.stopAccessingSecurityScopedResource() } }
                guard external == nil || scoped else { throw CocoaError(.fileWriteNoPermission) }
                if manual {
                    try Self.writeManual(data, folder: folder, name: name)
                } else {
                    try Self.write(data, folder: folder, name: name, tag: tag)
                }
            }.value
            lastBackup = .now
            lastError = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            lastError = "Sauvegarde impossible : \(error.localizedDescription). Choisis à nouveau le dossier dans Réglages."
            return false
        }
    }

    /// Le dossier et le nom distinguent les copies manuelles de la rotation automatique.
    nonisolated private static func writeManual(_ data: Data, folder: URL, name: String) throws {
        let fm = FileManager.default
        let manualFolder = folder.appendingPathComponent("Sauvegardes manuelles", isDirectory: true)
        try fm.createDirectory(at: manualFolder, withIntermediateDirectories: true)
        let date = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let fileName = "\(name) - \(date) - \(UUID().uuidString).sidenotes"
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: manualFolder, options: [], error: &coordError) { dir in
            do {
                let url = dir.appendingPathComponent(fileName)
                guard !fm.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
                try data.write(to: url, options: .atomic)
            } catch { writeError = error }
        }
        if let error = coordError ?? writeError { throw error }
    }

    /// Écrit « Titre [id].sidenotes » et conserve l'ancienne version en « Titre [id] (précédent).sidenotes ».
    /// Le repère [id] évite les doublons quand le cahier est renommé.
    nonisolated private static func write(_ data: Data, folder: URL, name: String, tag: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(name).sidenotes")
        let previous = folder.appendingPathComponent("\(name) (précédent).sidenotes")

        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordError) { dir in
            do {
                let existing = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                let mine = existing.filter {
                    let name = $0.deletingPathExtension().lastPathComponent
                    return $0.pathExtension == "sidenotes" && (name.hasSuffix(tag) || name.hasSuffix(tag + " (précédent)"))
                }
                let currents = mine.filter { !$0.deletingPathExtension().lastPathComponent.hasSuffix(tag + " (précédent)") }
                let current = currents.contains(target) ? target : currents.sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da > db
                }.first
                // Préparer la nouvelle archive et la précédente avant de remplacer la version actuelle.
                let temporary = dir.appendingPathComponent(".backup-" + UUID().uuidString)
                defer { try? fm.removeItem(at: temporary) }
                try data.write(to: temporary, options: .atomic)
                var rotated = false
                if let current,
                   let oldData = try? Data(contentsOf: current, options: .mappedIfSafe),
                   let oldArchive = try? JSONDecoder().decode(NotebookArchive.self, from: oldData),
                   oldArchive.format == "sidenotes-notebook", [1, 2].contains(oldArchive.version),
                   "[\(oldArchive.document.id.uuidString)]" == tag {
                    let prior = dir.appendingPathComponent(".backup-previous-" + UUID().uuidString)
                    defer { try? fm.removeItem(at: prior) }
                    try fm.copyItem(at: current, to: prior)
                    if fm.fileExists(atPath: previous.path) { _ = try fm.replaceItemAt(previous, withItemAt: prior) }
                    else { try fm.moveItem(at: prior, to: previous) }
                    rotated = true
                }
                if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: temporary) }
                else { try fm.moveItem(at: temporary, to: target) }
                // Aucun ancien fichier n'est supprimé avant le succès de la nouvelle archive.
                // Nettoyer seulement après création confirmée des deux générations ; sinon conserver les anciennes copies.
                if rotated {
                    for old in mine where old != target && old != previous { try? fm.removeItem(at: old) }
                }
            } catch {
                writeError = error
            }
        }
        if let e = coordError ?? writeError { throw e }
    }
}
