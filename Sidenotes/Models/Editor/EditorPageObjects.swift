import Foundation

/// Une seule source de données par domaine. Les lectures anciennes peuvent
/// observer la collection ; les vues de page n'observent que leur UUID.
@MainActor
final class EditorPageObjects<Value: Equatable> {
    private var values: [UUID: Value] = [:]
    private let revisions = PageObservationRevisions()
    var all: [UUID: Value] { _ = revisions.allVersion; return values }
    func value(for page: UUID) -> Value? { _ = revisions.key(for: page); return values[page] }

    @discardableResult
    func replace(_ next: [UUID: Value]) -> Set<UUID> {
        var changed = Set<UUID>()
        for (page, value) in values where next[page] != value { changed.insert(page) }
        for page in next.keys where values[page] == nil { changed.insert(page) }
        guard !changed.isEmpty else { return [] }
        values = next
        for id in changed { revisions.invalidate(id) }
        return changed
    }

    func retainPages(_ pages: Set<UUID>) { revisions.retainPages(pages) }
}
