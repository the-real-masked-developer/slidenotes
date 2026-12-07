import Foundation

/// File d'I/O série : seuls des octets, URL et valeurs Sendable traversent la frontière.
/// Aucun Timer, thread occupé au repos, modèle observable ou objet UIKit/PencilKit.
enum StorageIOWorker {
    private static let queue = DispatchQueue(label: "com.monnom.sidenotes.storage-io", qos: .utility)

    static func submit<Value: Sendable>(_ operation: @escaping @Sendable () -> Value) -> StorageWriteJob<Value> {
        StorageWriteJob(queue: queue, operation: operation)
    }

    static func perform<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let result: Value = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try operation()) }
                catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        return result
    }

    struct RemoteProbe: Sendable {
        let peers: [String]
        let requiresReconciliation: Bool
    }

    /// Sondage en lecture seule. La fusion reste dans le store, sur son acteur,
    /// et toute incertitude oblige à réutiliser le chemin de réconciliation existant.
    static func probe(notebook: URL, seen: [String: Date]?, inspectPages: Bool) async throws -> RemoteProbe {
        try await perform {
            let peers = SyncIO.othersPresent(in: notebook)
            guard inspectPages, let seen else { return RemoteProbe(peers: peers, requiresReconciliation: true) }
            let fm = FileManager.default
            guard let pages = try? fm.contentsOfDirectory(at: SyncIO.pagesDir(notebook),
                        includingPropertiesForKeys: [.contentModificationDateKey]),
                  let root = try? fm.contentsOfDirectory(at: notebook, includingPropertiesForKeys: nil)
            else { return RemoteProbe(peers: peers, requiresReconciliation: true) }
            let meta = SyncIO.metaURL(notebook)
            let urls = [meta] + pages
            var dates: [String: Date] = [:]
            for url in urls {
                guard let date = SyncIO.modificationDate(url) else {
                    return RemoteProbe(peers: peers, requiresReconciliation: true)
                }
                dates[url.lastPathComponent] = date
            }
            if dates != seen || pages.contains(where: { $0.pathExtension == "icloud" }) {
                return RemoteProbe(peers: peers, requiresReconciliation: true)
            }
            // Ne pas se fier aux dates pour les conflits iCloud de fichiers d'encre.
            for url in urls + root.filter({ $0.pathExtension == "pk" }) {
                if NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty == false {
                    return RemoteProbe(peers: peers, requiresReconciliation: true)
                }
            }
            return RemoteProbe(peers: peers, requiresReconciliation: false)
        }
    }
}
