import Foundation
import CoreGraphics

/// Valeur cohérente de la géométrie d'un carnet, sans accès au modèle ni à UIKit.
struct NotebookLayoutGeometry {
    let widths: [CGFloat]
    let heights: [CGFloat]
    let horizontal: Bool
    let origins: [CGPoint]
    let totalSize: CGSize
    private let index: PageLayoutIndex
    private let gap: CGFloat

    init(widths: [CGFloat], heights: [CGFloat], horizontal: Bool,
         gap: CGFloat, minimumSize: CGSize) {
        self.widths = widths
        self.heights = heights
        self.horizontal = horizontal
        self.gap = gap
        let maxW = widths.max() ?? minimumSize.width
        var position: CGFloat = 0
        if horizontal {
            origins = widths.map { width in
                defer { position += width + gap }
                return CGPoint(x: position, y: 0)
            }
            totalSize = CGSize(width: max(position - gap, minimumSize.width),
                               height: max(heights.max() ?? 0, minimumSize.height))
        } else {
            origins = zip(widths, heights).map { width, height in
                defer { position += height + gap }
                return CGPoint(x: (maxW - width) / 2, y: position)
            }
            totalSize = CGSize(width: maxW, height: max(position - gap, minimumSize.height))
        }
        index = PageLayoutIndex(origins: origins, lengths: horizontal ? widths : heights, horizontal: horizontal)
    }

    func frame(_ i: Int) -> CGRect? {
        guard origins.indices.contains(i), widths.indices.contains(i), heights.indices.contains(i) else { return nil }
        return CGRect(origin: origins[i], size: CGSize(width: widths[i], height: heights[i]))
    }

    func page(at point: CGPoint) -> Int {
        index.page(at: horizontal ? point.x : point.y, gap: gap)
    }

    func candidates(in rect: CGRect) -> Range<Int> {
        index.candidates(minimum: horizontal ? rect.minX : rect.minY,
                         maximum: horizontal ? rect.maxX : rect.maxY)
    }

    /// Ne pas notifier SwiftUI lorsque les dimensions et l'orientation sont identiques.
    func matches(widths: [CGFloat], heights: [CGFloat], horizontal: Bool) -> Bool {
        self.widths == widths && self.heights == heights && self.horizontal == horizontal
    }
}
