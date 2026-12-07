import Foundation

/// Index dérivé, jamais persisté. Les identités restent celles du modèle
/// historique ; un doublon conserve la première occurrence pour les lookups.
struct LibraryCatalogIndex {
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

    init(documents: [ScanDocument], records: [LibraryFolder]) {
        let dp = Dictionary(documents.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let fp = Dictionary(records.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        positions = dp; folderPositions = fp
        var hidden = Set<UUID>()
        for id in fp.keys {
            if FolderHierarchy.hasAncestor(id, parent: { fp[$0].map { records[$0].parentID } ?? nil },
                matches: { fp[$0].map { records[$0].deletedAt != nil } ?? false }) {
                hidden.insert(id)
            }
        }
        trashedAncestors = hidden
        func hiddenByFolder(_ id: UUID?) -> Bool { id.map { hidden.contains($0) } ?? false }
        let visible = documents.indices.filter { documents[$0].deletedAt == nil && !hiddenByFolder(documents[$0].folderID) }
        active = visible
        let ordered = visible.sorted { documents[$0].updatedAt > documents[$1].updatedAt }
        sorted = ordered
        trash = documents.indices.filter { documents[$0].deletedAt != nil && !hiddenByFolder(documents[$0].folderID) }
            .sorted { (documents[$0].deletedAt ?? .distantPast) > (documents[$1].deletedAt ?? .distantPast) }
        let visibleFolders = records.indices.filter { !hidden.contains(records[$0].id) }
        folders = visibleFolders
        trashedFolders = records.indices.filter { records[$0].deletedAt != nil && !hiddenByFolder(records[$0].parentID) }
            .sorted { (records[$0].deletedAt ?? .distantPast) > (records[$1].deletedAt ?? .distantPast) }
        documentsByFolder = Dictionary(grouping: ordered, by: { documents[$0].folderID })
        foldersByParent = Dictionary(grouping: visibleFolders.sorted {
            records[$0].name.localizedStandardCompare(records[$1].name) == .orderedAscending
        }, by: { records[$0].parentID })
    }
}
