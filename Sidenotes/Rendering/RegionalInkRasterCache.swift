import UIKit
import PencilKit

struct InkRasterTile {
    let key: RenderTile
    let raster: PageInkRaster
}

/// Cache dérivé, uniquement en mode expérimental. Le modèle PencilKit
/// reste canonique ; pas de stockage secondaire des traits.
@MainActor
final class RegionalInkRasterCache {
    private var previous = PKDrawing()
    private var index: InkRegionIndex?
    private var tiles: [RenderTile: PageInkRaster] = [:]
    private(set) var rasterizedTiles = 0

    func reset() {
        previous = PKDrawing()
        index = nil
        tiles.removeAll()
    }

    func update(_ drawing: PKDrawing, scale: CGFloat) -> [InkRasterTile]? {
        let strokes = drawing.strokes
        if strokes.isEmpty { reset(); return [] }
        guard var next = InkRegionIndex(scale: scale) else { reset(); return nil }
        let old = previous.strokes
        let sameScale = index?.scale == scale
        var dirty: Set<RenderTile> = []
        if sameScale, let current = index, old.count <= strokes.count,
           EditorInkEquality.same(previous, PKDrawing(strokes: Array(strokes.prefix(old.count)))) {
            next = current
            guard let changed = next.append(strokes.dropFirst(old.count).map(\.renderBounds)) else { reset(); return nil }
            dirty = changed
        } else {
            guard next.append(strokes.map(\.renderBounds)) != nil else { reset(); return nil }
            if sameScale, let current = index {
                // Undo, gomme, remplacement, réordre : comparaison exacte
                // des traits de chaque tuile, dans l'ordre historique.
                for (key, members) in next.members {
                    guard let prior = current.members[key], prior.count == members.count,
                          EditorInkEquality.same(PKDrawing(strokes: prior.map { old[$0] }),
                                                 PKDrawing(strokes: members.map { strokes[$0] })) else {
                        dirty.insert(key)
                        continue
                    }
                }
            } else {
                tiles.removeAll()
                dirty = Set(next.members.keys)
            }
        }
        var updated = tiles.filter { next.members[$0.key] != nil }
        for key in dirty {
            guard let members = next.members[key] else { continue }
            let rect = next.rect(for: key)
            let local = PKDrawing(strokes: members.map { strokes[$0] })
            var image = UIImage()
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = local.image(from: rect, scale: scale)
            }
            guard image.cgImage != nil else { reset(); return nil }
            updated[key] = PageInkRaster(image: image, rect: rect, resolution: scale)
            rasterizedTiles += 1
        }
        guard updated.count == next.members.count else { reset(); return nil }
        index = next
        previous = drawing
        tiles = updated
        return updated.keys.sorted { ($0.y, $0.x) < ($1.y, $1.x) }.compactMap { key in
            updated[key].map { InkRasterTile(key: key, raster: $0) }
        }
    }
}
