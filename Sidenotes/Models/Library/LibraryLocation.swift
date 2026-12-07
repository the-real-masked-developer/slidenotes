import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Emplacement (iCloud Drive / cet appareil)

    /// Déplace (copie) la bibliothèque vers le dossier choisi et l'utilise désormais.
    /// Si ce dossier contient déjà une bibliothèque (autre appareil, réinstallation), les deux sont fusionnées.
    func moveLibrary(to picked: URL) throws {
        retryPendingWrites()
        guard !hasPendingWrites, journalBlocked.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        guard openNotebookID == nil else { throw NSError(domain: "Sidenotes.Storage", code: 3, userInfo: [NSLocalizedDescriptionKey: "Ferme le carnet avant de changer l'emplacement de la bibliothèque."]) }
        let oldRoot = root
        guard !BackupManager.shared.isRunning else { throw CocoaError(.fileWriteUnknown) }
        _ = try StorageManager.shared.connect(to: picked) { newRoot in
            if oldRoot.standardizedFileURL != newRoot.standardizedFileURL { try mergeLibrary(from: oldRoot, into: newRoot) }
        }
        load()
        SettingsMirror.restoreIfNeeded()
        SettingsMirror.save()
    }

    func moveLibraryToDevice() throws {
        retryPendingWrites()
        guard !hasPendingWrites, journalBlocked.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        guard openNotebookID == nil else { throw NSError(domain: "Sidenotes.Storage", code: 3, userInfo: [NSLocalizedDescriptionKey: "Ferme le carnet avant de changer l'emplacement de la bibliothèque."]) }
        guard !BackupManager.shared.isRunning else { throw CocoaError(.fileWriteUnknown) }
        let oldRoot = root
        let local = StorageManager.shared.localRoot
        if oldRoot.standardizedFileURL != local.standardizedFileURL { try mergeLibrary(from: oldRoot, into: local) }
        StorageManager.shared.useLocal()
        load()
    }

    private func mergeLibrary(from source: URL, into dest: URL) throws {
        let fm = FileManager.default
        let src = source.standardizedFileURL.resolvingSymlinksInPath().path
        let dst = dest.standardizedFileURL.resolvingSymlinksInPath().path
        if src == dst { return }
        guard !dst.hasPrefix(src + "/"), !src.hasPrefix(dst + "/") else {
            throw NSError(domain: "Sidenotes.Storage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Choisis un dossier distinct de la bibliothèque actuelle."])
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var operationError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], writingItemAt: dest, options: [], error: &coordinationError) { from, to in
            do {
                let items = try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isDirectoryKey])
                // Ne jamais écraser un carnet existant ni basculer sur une copie partielle.
                let dirs = try items.filter { item in
                    guard UUID(uuidString: item.lastPathComponent) != nil else { return false }
                    return try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                }
                let decoder = JSONDecoder()
                func folders(at root: URL) throws -> [LibraryFolder] {
                    let url = root.appendingPathComponent("folders.json")
                    guard fm.fileExists(atPath: url.path) else { return [] }
                    return try decoder.decode([LibraryFolder].self, from: Data(contentsOf: url))
                }
                let a = try folders(at: from), b = try folders(at: to)
                for item in dirs {
                    let target = to.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                    if fm.fileExists(atPath: target.path),
                       !fm.contentsEqual(atPath: item.path, andPath: target.path) {
                        throw NSError(domain: "Sidenotes.Storage", code: 2, userInfo: [NSLocalizedDescriptionKey: "Le dossier contient une autre version d'un carnet. Aucun carnet n'a été remplacé. Choisis un dossier distinct pour conserver les deux bibliothèques."])
                    }
                }
                for item in dirs {
                    let target = to.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                    if !fm.fileExists(atPath: target.path) {
                        let staging = to.appendingPathComponent(".migration-" + UUID().uuidString, isDirectory: true)
                        defer { try? fm.removeItem(at: staging) }
                        try fm.copyItem(at: item, to: staging)
                        guard fm.contentsEqual(atPath: item.path, andPath: staging.path) else { throw CocoaError(.fileReadCorruptFile) }
                        try fm.moveItem(at: staging, to: target)
                    }
                }
                let merged = b + a.filter { f in !b.contains { $0.id == f.id } }
                try JSONEncoder().encode(merged).write(to: to.appendingPathComponent("folders.json"), options: .atomic)
            } catch { operationError = error }
        }
        if let error = coordinationError { throw error }
        if let error = operationError { throw error }
    }

}
