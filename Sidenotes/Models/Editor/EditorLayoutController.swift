import Foundation
import CoreGraphics
import Observation

/// Propriétaire de l'ordre, de l'index, de la géométrie et de la navigation.
@MainActor @Observable
final class EditorLayoutController {
    private(set) var pageIDs: [UUID] = []
    @ObservationIgnored private var idIndex = PageIDIndex()
    private(set) var geometry: NotebookLayoutGeometry
    private(set) var revision = 0
    private(set) var currentPage = 0
    private(set) var scrollRequest: (index: Int, token: Int, page: UUID)?
    @ObservationIgnored private var scrollToken = 0
    private(set) var scrollTarget: CGRect?
    private let gap: CGFloat
    private let minimumSize: CGSize

    init(gap: CGFloat, minimumSize: CGSize) {
        self.gap = gap
        self.minimumSize = minimumSize
        geometry = NotebookLayoutGeometry(widths: [], heights: [], horizontal: false,
                                          gap: gap, minimumSize: minimumSize)
    }

    func replaceOrder(_ ids: [UUID]) {
        guard ids != pageIDs else { return }
        let active = pageIDs.indices.contains(currentPage) ? pageIDs[currentPage] : nil
        idIndex = PageIDIndex(ids)
        pageIDs = ids
        if let active, let next = idIndex[active], next != currentPage { currentPage = next }
        if let request = scrollRequest, let next = idIndex[request.page], next != request.index {
            scrollRequest = (next, request.token, request.page)
        }
    }

    func index(of id: UUID) -> Int? {
        _ = pageIDs
        return idIndex[id]
    }

    /// Indice indicatif pour une lecture du contenu par UUID, validé par le
    /// stockage. Un réordre n'invalide pas une vue de contenu inchangé.
    func lookupHint(for id: UUID) -> Int? { idIndex[id] }

    @discardableResult
    func rebuild(widths: [CGFloat], heights: [CGFloat], horizontal: Bool) -> Bool {
        guard !geometry.matches(widths: widths, heights: heights, horizontal: horizontal) else { return false }
        geometry = NotebookLayoutGeometry(widths: widths, heights: heights, horizontal: horizontal,
                                          gap: gap, minimumSize: minimumSize)
        return true
    }

    func markChanged() { revision += 1 }

    func clampCurrentPage() {
        if currentPage >= pageIDs.count { currentPage = max(pageIDs.count - 1, 0) }
    }

    func updateCurrentPage(center: CGPoint) {
        let next = geometry.page(at: center)
        if next != currentPage { currentPage = next }
    }

    func scroll(to index: Int, target: CGRect? = nil) {
        guard pageIDs.indices.contains(index) else { return }
        scrollTarget = target
        scrollToken += 1
        scrollRequest = (index, scrollToken, pageIDs[index])
        currentPage = index
    }

    func visibleIndices(in rect: CGRect, pinned: [UUID]) -> [Int] {
        let range = geometry.candidates(in: rect)
        guard !pinned.isEmpty else { return Array(range) }
        var indices = Set(range)
        for id in pinned { if let i = self.index(of: id) { indices.insert(i) } }
        return indices.sorted()
    }
    @discardableResult
    func rebuild(horizontal: Bool, width: (UUID) -> CGFloat, height: (UUID) -> CGFloat) -> Bool {
        let heights = pageIDs.map(height)
        let widths = pageIDs.map(width)
        return rebuild(widths: widths, heights: heights, horizontal: horizontal)
    }

    func displayHeight(for id: UUID, fallback: CGFloat) -> CGFloat {
        guard let i = index(of: id), geometry.heights.indices.contains(i) else { return fallback }
        return geometry.heights[i]
    }

}
