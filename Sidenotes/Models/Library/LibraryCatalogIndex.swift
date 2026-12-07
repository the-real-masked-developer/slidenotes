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

    private let keys: [Key]
    let positions: [UUID: Int]
    let folderPositions: [UUID: Int]
    let trashedAncestors: Set<UUID>
    let active: [Int]
    let sorted: [Int]
    let trash: [Int]
    let folders: [Int]
    let trashedFolders: [Int]
    let documentsByFolder: [UUID?: [Int]]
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
