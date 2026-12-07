import Foundation

/// Un delta ne retient que les valeurs ajoutées, retirées ou modifiées.
/// La présence d'une clé est préservée, y compris pour une valeur vide.
struct DictionaryDelta<Key: Hashable, Value> {
    private struct Entry {
        let key: Key
        let before: Value?
        let after: Value?
    }
    private let entries: [Entry]
    var count: Int { entries.count }

    init(before: [Key: Value], after: [Key: Value], equal: (Value, Value) -> Bool) {
        var changed: [Entry] = []
        for (key, old) in before {
            if let new = after[key] {
                if !equal(old, new) { changed.append(Entry(key: key, before: old, after: new)) }
            } else {
                changed.append(Entry(key: key, before: old, after: nil))
            }
        }
        for (key, new) in after where before[key] == nil {
            changed.append(Entry(key: key, before: nil, after: new))
        }
        entries = changed
    }

    func apply(to values: inout [Key: Value], forward: Bool) {
        for entry in entries {
            values[entry.key] = forward ? entry.after : entry.before
        }
    }
}

extension DictionaryDelta where Value: Equatable {
    init(before: [Key: Value], after: [Key: Value]) {
        self.init(before: before, after: after, equal: ==)
    }
}
