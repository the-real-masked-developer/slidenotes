import Foundation

/// La topologie des dossiers est indépendante du contenu et des dates des carnets.
struct LibraryFolderIndex {
    struct Key: Equatable {
        let id: UUID
        let parent: UUID?
        let name: String
        let deletedAt: Date?
        init(_ record: LibraryFolder) {
            id = record.id; parent = record.parentID; name = record.name; deletedAt = record.deletedAt
        }
    }

    private let keys: [Key]
    let positions: [UUID: Int]
    let trashedAncestors: Set<UUID>
    let folders: [Int]
    let trash: [Int]
    let byParent: [UUID?: [Int]]

    init(records: [LibraryFolder]) {
        keys = records.map(Key.init)
        let fp = Dictionary(records.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        positions = fp
        var hidden = Set<UUID>()
        for id in fp.keys {
            if FolderHierarchy.hasAncestor(id, parent: { fp[$0].map { records[$0].parentID } ?? nil },
                matches: { fp[$0].map { records[$0].deletedAt != nil } ?? false }) {
                hidden.insert(id)
            }
        }
        trashedAncestors = hidden
        let visible = records.indices.filter { !hidden.contains(records[$0].id) }
        folders = visible
        trash = records.indices.filter {
            records[$0].deletedAt != nil && !(records[$0].parentID.map { hidden.contains($0) } ?? false)
        }.sorted { (records[$0].deletedAt ?? .distantPast) > (records[$1].deletedAt ?? .distantPast) }
        byParent = Dictionary(grouping: visible.sorted {
            records[$0].name.localizedStandardCompare(records[$1].name) == .orderedAscending
        }, by: { records[$0].parentID })
    }

    func matches(_ records: [LibraryFolder]) -> Bool {
        keys.count == records.count && zip(keys, records).allSatisfy { $0.0 == Key($0.1) }
    }
}

/// Index dérivé, jamais persisté. Les identités restent celles du modèle
/// historique ; un doublon conserve la première occurrence pour les lookups.
struct LibraryCatalogIndex {
    struct Key: Equatable {
        let id: UUID
        let folder: UUID?
        let updatedAt: Date
        let deletedAt: Date?
        init(_ document: ScanDocument) {
            id = document.id; folder = document.folderID
            updatedAt = document.updatedAt; deletedAt = document.deletedAt
        }
    }

    private var keys: [Key]
    let positions: [UUID: Int]
    let folderPositions: [UUID: Int]
    let trashedAncestors: Set<UUID>
    private(set) var active: [Int]
    private(set) var sorted: [Int]
    private(set) var trash: [Int]
    let folders: [Int]
    let trashedFolders: [Int]
    private(set) var documentsByFolder: [UUID?: [Int]]
    let foldersByParent: [UUID?: [Int]]

    init(documents: [ScanDocument], records: [LibraryFolder], folderIndex: LibraryFolderIndex? = nil) {
        keys = documents.map(Key.init)
        positions = Dictionary(documents.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let folderIndex = folderIndex ?? LibraryFolderIndex(records: records)
        folderPositions = folderIndex.positions
        let hidden = folderIndex.trashedAncestors
        trashedAncestors = hidden
        func hiddenByFolder(_ id: UUID?) -> Bool { id.map { hidden.contains($0) } ?? false }
        let visible = documents.indices.filter { documents[$0].deletedAt == nil && !hiddenByFolder(documents[$0].folderID) }
        active = visible
        let ordered = visible.sorted { documents[$0].updatedAt > documents[$1].updatedAt }
        sorted = ordered
        trash = documents.indices.filter { documents[$0].deletedAt != nil && !hiddenByFolder(documents[$0].folderID) }
            .sorted { (documents[$0].deletedAt ?? .distantPast) > (documents[$1].deletedAt ?? .distantPast) }
        folders = folderIndex.folders
        trashedFolders = folderIndex.trash
        foldersByParent = folderIndex.byParent
        documentsByFolder = Dictionary(grouping: ordered, by: { documents[$0].folderID })
    }

    /// Mutation connue d'un carnet existant : ordre actif, groupe de
    /// dossier et corbeille ajustés localement. Un changement de structure
    /// de la bibliothèque continue de reconstruire l'index.
    mutating func updateDocument(at i: Int, documents: [ScanDocument]) -> Bool {
        guard keys.count == documents.count, keys.indices.contains(i) else { return false }
        let old = keys[i], next = Key(documents[i])
        guard old.id == next.id else { return false }
        let hidden = trashedAncestors
        func visible(_ key: Key) -> Bool { !(key.folder.map { hidden.contains($0) } ?? false) }
        let wasActive = old.deletedAt == nil && visible(old)
        let isActive = next.deletedAt == nil && visible(next)
        let wasTrash = old.deletedAt != nil && visible(old)
        let isTrash = next.deletedAt != nil && visible(next)
        func byUpdated(_ a: Int, _ b: Int) -> Bool {
            let lhs = documents[a].updatedAt, rhs = documents[b].updatedAt
            return lhs > rhs || (lhs == rhs && a < b)
        }
        func byDeleted(_ a: Int, _ b: Int) -> Bool {
            let lhs = documents[a].deletedAt ?? .distantPast, rhs = documents[b].deletedAt ?? .distantPast
            return lhs > rhs || (lhs == rhs && a < b)
        }
        func maintain(_ indices: inout [Int], had: Bool, has: Bool, precedes: (Int, Int) -> Bool) -> Bool {
            if !had && !has { return true }
            if had {
                guard let oldIndex = indices.firstIndex(of: i) else { return false }
                if has,
                   (oldIndex == 0 || precedes(indices[oldIndex - 1], i)),
                   (oldIndex + 1 == indices.count || precedes(i, indices[oldIndex + 1])) { return true }
                indices.remove(at: oldIndex)
            }
            if has {
                var lo = 0, hi = indices.count
                while lo < hi {
                    let mid = lo + (hi - lo) / 2
                    if precedes(indices[mid], i) { lo = mid + 1 } else { hi = mid }
                }
                indices.insert(i, at: lo)
            }
            return true
        }
        if wasActive != isActive, !maintain(&active, had: wasActive, has: isActive, precedes: { $0 < $1 }) { return false }
        guard maintain(&sorted, had: wasActive, has: isActive, precedes: byUpdated),
              maintain(&trash, had: wasTrash, has: isTrash, precedes: byDeleted) else { return false }

        if old.folder == next.folder {
            if wasActive || isActive {
                var group = documentsByFolder[next.folder] ?? []
                guard maintain(&group, had: wasActive, has: isActive, precedes: byUpdated) else { return false }
                documentsByFolder[next.folder] = group.isEmpty ? nil : group
            }
        } else {
            if wasActive {
                var group = documentsByFolder[old.folder] ?? []
                guard maintain(&group, had: true, has: false, precedes: byUpdated) else { return false }
                documentsByFolder[old.folder] = group.isEmpty ? nil : group
            }
            if isActive {
                var group = documentsByFolder[next.folder] ?? []
                guard maintain(&group, had: false, has: true, precedes: byUpdated) else { return false }
                documentsByFolder[next.folder] = group
            }
        }
        keys[i] = next
        return true
    }

    mutating func updateTimestamp(at i: Int, documents: [ScanDocument]) -> Bool {
        updateDocument(at: i, documents: documents)
    }

    /// Après un chemin historique accepté, les clés doivent suivre les
    /// nouvelles dates, même si les positions n'ont pas changé.
    mutating func reconcileDocuments(_ documents: [ScanDocument]) -> Bool {
        guard matchesDocuments(documents) else { return false }
        keys = documents.map(Key.init)
        return true
    }

    /// Les champs de présentation et les pages ne participent pas aux tris.
    /// Une date mise à jour lors d'une sauvegarde ne nécessite pas non plus
    /// de reconstruire les index si le classement est toujours valide.
    func matchesDocuments(_ documents: [ScanDocument]) -> Bool {
        guard keys.count == documents.count else { return false }
        if zip(keys, documents).allSatisfy({ $0.0 == Key($0.1) }) { return true }
        guard zip(keys, documents).allSatisfy({ key, doc in
            key.id == doc.id && key.folder == doc.folderID &&
                (key.deletedAt == nil) == (doc.deletedAt == nil)
        }) else { return false }
        // sorted() est stable : en cas d'égalité, l'ordre original des
        // indices doit être conservé, y compris après un changement de date.
        func stillOrdered(_ indices: [Int], date: (Int) -> Date) -> Bool {
            zip(indices, indices.dropFirst()).allSatisfy { a, b in
                let first = date(a), second = date(b)
                return first > second || (first == second && a < b)
            }
        }
        return stillOrdered(sorted, date: { documents[$0].updatedAt })
            && stillOrdered(trash, date: { documents[$0].deletedAt ?? .distantPast })
    }
}
