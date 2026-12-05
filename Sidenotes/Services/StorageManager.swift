import Foundation
import Observation

/// Où vit la bibliothèque.
/// • « Sur cet appareil » : dossier interne de l'app (supprimé avec l'app).
/// • « Dossier choisi » : iCloud Drive (synchro iPhone ↔ iPad) ou « Sur mon iPhone ». Les données
///   sont hors de l'app : elles survivent à une suppression / réinstallation.
/// Le signet du dossier est gardé dans le trousseau, qui survit à la réinstallation :
/// au redémarrage, la bibliothèque est retrouvée sans rien demander (sinon, un seul geste pour la reconnecter).
@MainActor @Observable
final class StorageManager {
    static let shared = StorageManager()
    static let libraryFolderName = "Sidenotes Library"   // anciens réglages seulement (signet sur le dossier parent)
    private static let bookmarkKey = "library_folder_bookmark"
    private static let setupDoneKey = "library_setup_done"   // trousseau : l'app a déjà été configurée
    private static let childKey = "library_folder_is_parent"  // le signet pointe sur le dossier parent

    private(set) var externalRoot: URL?          // dossier choisi par l'utilisateur
    private(set) var needsReconnect = false      // un dossier était configuré mais n'est plus accessible
    private(set) var isFirstLaunch = false

    @ObservationIgnored private var accessing: URL?

    var localRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library", isDirectory: true)
    }

    /// Racine actuellement utilisée.
    var root: URL { externalRoot ?? localRoot }
    var isExternal: Bool { externalRoot != nil }
    var isICloud: Bool { externalRoot?.path.contains("Mobile Documents") ?? false }

    var locationDescription: String {
        guard let r = externalRoot else { return "Sur cet appareil (dans l'app)" }
        return isICloud ? "iCloud Drive › \(r.deletingLastPathComponent().lastPathComponent) › \(r.lastPathComponent)"
                        : "\(r.deletingLastPathComponent().lastPathComponent) › \(r.lastPathComponent)"
    }

    private init() {
        resolve()
    }

    /// Au lancement : rouvre le dossier mémorisé dans le trousseau.
    func resolve() {
        let configured = Keychain.get(Self.setupDoneKey, secret: false) != nil
        guard let data = Keychain.data(Self.bookmarkKey, secret: false) else {
            externalRoot = nil
            isFirstLaunch = !configured
            return
        }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
           SecurityScope.begin(url) {
            accessing = url
            if stale, let fresh = try? url.bookmarkData() { Keychain.setData(fresh, for: Self.bookmarkKey, secret: false) }
            let root = Keychain.get(Self.childKey, secret: false) == "1"
                ? url.appendingPathComponent(Self.libraryFolderName, isDirectory: true) : url
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            externalRoot = root
            needsReconnect = false
        } else {
            externalRoot = nil
            needsReconnect = true      // la bibliothèque existe ailleurs : on demandera de la reconnecter
        }
    }

    /// L'utilisateur a choisi un dossier (iCloud Drive, Sur mon iPhone…) : la bibliothèque vit
    /// exactement dans ce dossier, sans sous-dossier caché, pour qu'il retrouve ses carnets là où il les a mis.
    func connect(to picked: URL, prepare: (URL) throws -> Void) throws -> URL {
        guard SecurityScope.begin(picked) else { throw CocoaError(.fileReadNoPermission) }
        var committed = false
        defer { if !committed { picked.stopAccessingSecurityScopedResource() } }
        let root = picked
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bookmark = try picked.bookmarkData()     // signet sur le dossier choisi (droit d'accès accordé)
        try prepare(root)   // l'ancien accès reste valide jusqu'à la fin de la copie
        let previousChild = Keychain.data(Self.childKey, secret: false)
        guard Keychain.set("0", for: Self.childKey, secret: false) else { throw CocoaError(.fileWriteNoPermission) }
        guard Keychain.setData(bookmark, for: Self.bookmarkKey, secret: false) else {
            Keychain.setData(previousChild, for: Self.childKey, secret: false)
            throw CocoaError(.fileWriteNoPermission)
        }
        accessing?.stopAccessingSecurityScopedResource()
        committed = true
        accessing = picked
        markConfigured()
        externalRoot = root
        needsReconnect = false
        return root
    }

    func useLocal() {
        Keychain.setData(nil, for: Self.bookmarkKey, secret: false)
        accessing?.stopAccessingSecurityScopedResource()
        accessing = nil
        externalRoot = nil
        needsReconnect = false
        markConfigured()
    }

    /// « Plus tard » : on utilise le stockage local pour cette session, sans oublier le dossier configuré.
    func dismissReconnect() { needsReconnect = false }

    func markConfigured() {
        Keychain.set("1", for: Self.setupDoneKey, secret: false)
        isFirstLaunch = false
    }

    // MARK: Fichiers iCloud non téléchargés

    /// iCloud Drive remplace parfois un fichier par « .nom.icloud » : on demande son téléchargement.
    static func requestDownloads(in folder: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: []) else { return }
        for item in items where item.lastPathComponent.hasPrefix(".") && item.pathExtension == "icloud" {
            var name = item.deletingPathExtension().lastPathComponent
            name.removeFirst()
            try? fm.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(name))
        }
    }
}

/// Copie des réglages dans le dossier de la bibliothèque : après une réinstallation, tout revient.
enum SettingsMirror {
    private static let prefixes = ["tool.", "paper", "flash", "autoCapture", "enhance", "openai", "aiProvider",
                                   "shortcutName", "githubModel", "price_", "eur_rate", "monthly_budget",
                                   "spent_", "fingerDrawing", "autoBackup", "notesLanguage", "studyField",
                                   "slideLayout", "autoSideNotes", "imageProvider", "gemini", "diagramMode", "geminiRouting", "palettes.",
                                   "energy.profile", "appearance.theme", "keyboard.", "ink.", "photo.showText", "ocr.schemaText"]
    private static let fileName = "settings.json"
    // Les clés d’API ne doivent jamais être copiées, y compris d’anciennes préférences locales.
    private static func isMirrorable(_ key: String) -> Bool {
        ![SettingsKeys.apiKey, SettingsKeys.githubToken, SettingsKeys.geminiKey, "backupFolderBookmark"].contains(key)
            && prefixes.contains { key.hasPrefix($0) }
    }

    @MainActor static func save() {
        let all = UserDefaults.standard.dictionaryRepresentation().filter { k, _ in isMirrorable(k) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: all, format: .binary, options: 0) else { return }
        try? data.write(to: StorageManager.shared.root.appendingPathComponent(fileName), options: .atomic)
    }

    /// Restaure les réglages s'ils sont absents (première ouverture après réinstallation).
    @MainActor static func restoreIfNeeded() {
        let d = UserDefaults.standard
        guard d.object(forKey: "settings_restored") == nil else { return }
        let url = StorageManager.shared.root.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        d.set(true, forKey: "settings_restored")
        for (k, v) in dict where isMirrorable(k) && d.object(forKey: k) == nil { d.set(v, forKey: k) }
    }
}
