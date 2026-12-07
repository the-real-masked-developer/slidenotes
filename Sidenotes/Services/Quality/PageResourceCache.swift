import Foundation

/// Cache de médias organisé par page et génération. Un changement de version
/// remplace le seul compartiment concerné ; libérer une page ne parcourt pas le carnet.
struct PageResourceCache<Value> {
    private struct Bucket {
        let version: Int
        var values: [String: Value] = [:]
    }
    private var buckets: [UUID: Bucket] = [:]

    mutating func value(page: UUID, version: Int, key: String, load: () -> Value?) -> Value? {
        if buckets[page]?.version != version {
            buckets[page] = Bucket(version: version)
        }
        if let cached = buckets[page]?.values[key] { return cached }
        guard let loaded = load() else { return nil } // un média iCloud indisponible sera retenté
        buckets[page]?.values[key] = loaded
        return loaded
    }

    mutating func release(_ page: UUID) { buckets.removeValue(forKey: page) }
    mutating func retainPages(_ pages: Set<UUID>) { buckets = buckets.filter { pages.contains($0.key) } }
}

/// Cache borné de miniatures : un emplacement par UUID, validé par sa clé de rendu.
struct PagePreviewCache<Value> {
    private var entries: [UUID: (key: String, value: Value)] = [:]
    private let limit: Int

    init(limit: Int = 48) { self.limit = max(0, limit) }
    var count: Int { entries.count }

    func value(page: UUID, key: String) -> Value? {
        guard let entry = entries[page], entry.key == key else { return nil }
        return entry.value
    }

    mutating func store(_ value: Value?, page: UUID, key: String) {
        guard let value, limit > 0 else { entries.removeValue(forKey: page); return }
        if entries[page] == nil, entries.count >= limit, let victim = entries.keys.first {
            entries.removeValue(forKey: victim)
        }
        entries[page] = (key, value)
    }

    mutating func retainPages(_ pages: Set<UUID>) { entries = entries.filter { pages.contains($0.key) } }
    mutating func removeAll() { entries.removeAll(keepingCapacity: true) }
}
