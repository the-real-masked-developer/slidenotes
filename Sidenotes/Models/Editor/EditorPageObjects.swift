import Foundation

/// Une seule source de données par domaine. Les lectures anciennes peuvent
/// observer la collection ; les vues de page n'observent que leur UUID.
@MainActor
final class EditorPageObjects<Value: Equatable> {
    private var values: [UUID: Value] = [:]
    private let revisions = PageObservationRevisions()
    var all: [UUID: Value] { _ = revisions.allVersion; return values }
    func value(for page: UUID) -> Value? { _ = revisions.key(for: page); return values[page] }
    func unobservedValue(for page: UUID) -> Value? { values[page] }
    func assignChanged(_ value: Value?, on page: UUID) {
        values[page] = value
        revisions.invalidate(page)
    }

    /// Mutation connue : aucune comparaison avec les autres pages.
    @discardableResult
    func set(_ next: Value?, on page: UUID) -> Bool {
        guard values[page] != next else { return false }
        values[page] = next
        revisions.invalidate(page)
        return true
    }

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


/// Index dérivé des objets d'une page. Les tableaux ordonnés restent la source
/// unique ; aucune copie intégrale d'un carnet ni identité persistée nouvelle.
@MainActor
final class EditorPageItems<Element: Identifiable & Equatable> where Element.ID == UUID {
    private let storage = EditorPageObjects<[Element]>()
    @MainActor private final class PageIndex {
        var positions: [UUID: Int] = [:]
        let revisions = PageObservationRevisions()
    }
    private var indices: [UUID: PageIndex] = [:]
    private var owners: [UUID: Set<UUID>] = [:]
    private let ownerRevisions = PageObservationRevisions()
    private let presenceRevisions = PageObservationRevisions()

    var all: [UUID: [Element]] { storage.all }
    func value(for page: UUID) -> [Element]? { storage.value(for: page) }
    func hasValue(for page: UUID) -> Bool {
        _ = presenceRevisions.key(for: page)
        return storage.unobservedValue(for: page) != nil
    }

    private func index(for page: UUID) -> PageIndex {
        if let result = indices[page] { return result }
        let result = PageIndex()
        indices[page] = result
        return result
    }

    func pages(for object: UUID) -> Set<UUID> {
        _ = ownerRevisions.key(for: object)
        return owners[object] ?? []
    }

    func object(_ id: UUID, on page: UUID) -> Element? {
        let index = index(for: page)
        _ = index.revisions.key(for: id)
        guard let i = index.positions[id] else { return nil }
        return storage.unobservedValue(for: page)?[i]
    }

    @discardableResult
    func set(_ next: [Element]?, on page: UUID) -> Bool {
        let previous = storage.unobservedValue(for: page)
        guard previous != next else { return false }
        let old = previous ?? [], new = next ?? []
        let index = index(for: page)
        let oldPositions = index.positions
        let newPositions = Dictionary(new.enumerated().map { ($0.element.id, $0.offset) },
                                      uniquingKeysWith: { first, _ in first })
        for id in oldPositions.keys where newPositions[id] == nil {
            owners[id]?.remove(page)
            if owners[id]?.isEmpty == true { owners[id] = nil }
            ownerRevisions.invalidateObserved(id)
            if owners[id] == nil { ownerRevisions.discard(id) }
        }
        for id in newPositions.keys where oldPositions[id] == nil {
            owners[id, default: []].insert(page)
            ownerRevisions.invalidateObserved(id)
        }
        index.positions = newPositions
        storage.assignChanged(next, on: page)
        if (previous == nil) != (next == nil) { presenceRevisions.invalidateObserved(page) }
        for id in Set(oldPositions.keys).union(newPositions.keys) {
            if oldPositions[id].map({ old[$0] }) != newPositions[id].map({ new[$0] }) {
                index.revisions.invalidateObserved(id)
                if newPositions[id] == nil { index.revisions.discard(id) }
            }
        }
        return true
    }

    /// Une mutation d'objet connu ne parcourt ni les autres pages ni les
    /// autres objets. Un changement d'identité exceptionnel reconstruit l'index local.
    @discardableResult
    func update(_ id: UUID, on page: UUID, _ change: (inout Element) -> Void) -> Bool {
        guard let index = indices[page], let i = index.positions[id],
              var list = storage.unobservedValue(for: page) else { return false }
        let before = list[i]
        change(&list[i])
        guard before != list[i] else { return false }
        if list[i].id != id { return set(list, on: page) }
        storage.assignChanged(list, on: page)
        index.revisions.invalidateObserved(id)
        return true
    }

    @discardableResult
    func replace(_ next: [UUID: [Element]]) -> Set<UUID> {
        var changed = Set<UUID>()
        for page in Set(storage.all.keys).union(next.keys) {
            if set(next[page], on: page) { changed.insert(page) }
        }
        return changed
    }

    func retainPages(_ pages: Set<UUID>) {
        // Les données sont retirées uniquement par les commandes structurelles.
        // Ne pas effacer l'index d'une page qui contient encore des données.
        for page in Array(indices.keys) where !pages.contains(page) {
            if storage.unobservedValue(for: page) == nil { indices[page] = nil }
            else { indices[page]?.revisions.retainPages([]) }
        }
        storage.retainPages(pages)
        presenceRevisions.retainPages(pages)
    }
}

/// Une requête de focus a une seule cible. Les consommateurs historiques
/// observent current ; les vues locales observent uniquement leur clé.
@MainActor
final class EditorScopedFocus<Value: Equatable> {
    private var storage: Value?
    private let key: (Value) -> UUID
    private let revisions = PageObservationRevisions()
    init(key: @escaping (Value) -> UUID) { self.key = key }

    var current: Value? { _ = revisions.allVersion; return storage }
    func value(for id: UUID) -> Value? {
        _ = revisions.key(for: id)
        return storage.flatMap { key($0) == id ? $0 : nil }
    }
    func set(_ next: Value?) {
        guard storage != next else { return }
        let oldKey = storage.map(key), newKey = next.map(key)
        storage = next
        if let oldKey { revisions.invalidateObserved(oldKey) }
        if let newKey, newKey != oldKey { revisions.invalidateObserved(newKey) }
    }
    func retainKeys(_ ids: Set<UUID>) { revisions.retainPages(ids) }
}
