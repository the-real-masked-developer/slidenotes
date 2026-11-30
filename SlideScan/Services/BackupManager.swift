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
    var folderDescription: String {
        _ = folderVersion
        return externalFolder?.lastPathComponent ?? "Sur mon iPhone › SlideScan › Sauvegardes"
    }

    func setExternalFolder(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        let data = try url.bookmarkData()
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        folderVersion += 1
        lastError = nil
        Task { await backupAll() }
    }

    func useInternalFolder() {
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
        guard let store else { return }
        for doc in store.documents { await backup(doc.id) }
    }

    // MARK: Écriture

    func backup(_ docID: UUID) async {
        pending[docID] = nil
        guard isEnabled, let store, let doc = store.document(docID) else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            let data = try await store.archiveData(docID)
            let external = externalFolder
            let folder = external ?? internalFolder
            let tag = "[\(docID.uuidString.prefix(6))]"
            let safeTitle = doc.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            let name = "\(safeTitle) \(tag)"

            try await Task.detached(priority: .utility) {
                let scoped = external?.startAccessingSecurityScopedResource() ?? false
                defer { if scoped { external?.stopAccessingSecurityScopedResource() } }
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
                let existing = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                let mine = existing.filter { $0.lastPathComponent.contains(tag) && $0.pathExtension == "slidenotes" }
                let current = mine.first { !$0.lastPathComponent.contains("(précédent)") }
                // L'ancienne « précédente » est remplacée par la dernière version actuelle.
                if let current {
                    for old in mine where old.lastPathComponent.contains("(précédent)") { try? fm.removeItem(at: old) }
                    try? fm.moveItem(at: current, to: previous)
                }
                try data.write(to: target, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let e = coordError ?? writeError { throw e }
    }
}
