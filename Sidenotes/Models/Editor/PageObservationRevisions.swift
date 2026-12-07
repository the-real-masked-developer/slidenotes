import Foundation
import Observation

/// Un observateur de page dépend de sa cellule et de l'époque globale,
/// jamais des mutations des cellules voisines.
@MainActor @Observable
final class PageObservationRevisions {
    @MainActor @Observable
    final class Cell {
        var value = 0
    }

    private var epoch = 0
    private(set) var allVersion = 0
    @ObservationIgnored private var cells: [UUID: Cell] = [:]

    private func cell(for page: UUID) -> Cell {
        if let cell = cells[page] { return cell }
        let cell = Cell()
        cells[page] = cell
        return cell
    }

    func key(for page: UUID) -> String { "\(epoch):\(cell(for: page).value)" }
    func localVersion(for page: UUID) -> Int { cell(for: page).value }
    func invalidate(_ page: UUID) { cell(for: page).value &+= 1; allVersion &+= 1 }
    func invalidateAll() { epoch &+= 1; allVersion &+= 1 }

    func retainPages(_ pages: Set<UUID>) {
        // Les UUID retirés ne gardent pas leurs observateurs dans la session.
        cells = cells.filter { pages.contains($0.key) }
    }
}
