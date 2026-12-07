import Foundation
import CoreGraphics

/// Réorganisation des couleurs par glisser : espace d'insertion visé, puis position finale.
enum ReorderMath {
    /// Espace d'insertion (0…count) pour un élément parti de `from` et glissé de `dx` (cases de largeur `slot`).
    static func gap(from: Int, dx: CGFloat, slot: CGFloat, count: Int) -> Int {
        let position: CGFloat = (CGFloat(from) + 0.5) * slot + dx
        let index = Int(position / slot + 0.5)
        return min(max(index, 0), count)
    }
    /// Indice final après « retirer puis insérer », ou nil si l'élément ne bouge pas.
    static func destination(from: Int, gap: Int) -> Int? {
        guard gap != from, gap != from + 1 else { return nil }
        return gap > from ? gap - 1 : gap
    }

    /// Déplacement relatif par identifiants : si un élément a disparu, annuler sans modifier la liste.
    static func movingIDs<T: Hashable>(_ values: [T], selected: Set<T>, target: T, after: Bool) -> [T] {
        let known = Set(values)
        guard known.count == values.count, !selected.isEmpty, selected.isSubset(of: known),
              let index = values.firstIndex(of: target) else { return values }
        let sources = IndexSet(values.indices.filter { selected.contains(values[$0]) })
        return moving(values, sources: sources, gap: index + (after ? 1 : 0))
    }

    /// Même sémantique que Array.move : le gap est exprimé avant retrait.
    static func moving<T>(_ values: [T], sources: IndexSet, gap: Int) -> [T] {
        let bounded = min(max(gap, 0), values.count)
        let indices = sources.filter { values.indices.contains($0) }
        let moving = indices.map { values[$0] }
        let removed = Set(indices)
        var result = values.indices.filter { !removed.contains($0) }.map { values[$0] }
        let destination = bounded - indices.filter { $0 < bounded }.count
        result.insert(contentsOf: moving, at: destination)
        return result
    }
}


/// Ordre des objets de page (fond → premier plan), déterministe même si
/// plusieurs appareils ont attribué le même rang. Les nouveaux objets sans
/// rang sont ajoutés au-dessus des rangs existants.
enum ObjectLayerOrder {
    enum Action { case front, back, forward, backward }
    // Repères virtuels, jamais stockés comme objets ni sélectionnés au lasso.
    static let keyboardBoundary = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let inkBoundary = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    static func moveWithinPlanes(_ order: [UUID], selected: Set<UUID>, action: Action) -> [UUID] {
        guard let keyboard = order.firstIndex(of: keyboardBoundary),
              let ink = order.firstIndex(of: inkBoundary), keyboard < ink else {
            return move(order, selected: selected, action: action)
        }
        let behind = move(Array(order[..<keyboard]), selected: selected, action: action)
        let middle = move(Array(order[(keyboard + 1)..<ink]), selected: selected, action: action)
        let front = move(Array(order[(ink + 1)...]), selected: selected, action: action)
        return behind + [keyboardBoundary] + middle + [inkBoundary] + front
    }
    static func sorted(_ entries: [(UUID, Int?)]) -> [UUID] {
        entries.enumerated().sorted { a, b in
            switch (a.element.1, b.element.1) {
            case let (x?, y?): return x == y ? a.offset < b.offset : x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map { $0.element.0 }
    }

    static func move(_ order: [UUID], selected: Set<UUID>, action: Action) -> [UUID] {
        var result = order
        switch action {
        case .front: return order.filter { !selected.contains($0) } + order.filter { selected.contains($0) }
        case .back: return order.filter { selected.contains($0) } + order.filter { !selected.contains($0) }
        case .forward:
            guard result.count > 1 else { return result }
            for i in stride(from: result.count - 2, through: 0, by: -1) {
                if selected.contains(result[i]) && !selected.contains(result[i + 1]) { result.swapAt(i, i + 1) }
            }
        case .backward:
            guard result.count > 1 else { return result }
            for i in 1..<result.count {
                if selected.contains(result[i]) && !selected.contains(result[i - 1]) { result.swapAt(i, i - 1) }
            }
        }
        return result
    }
}

