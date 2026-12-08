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
    private let memoryBudget: MarkerSurfaceBudget
    init(memoryBudget: MarkerSurfaceBudget = .inkRasters) { self.memoryBudget = memoryBudget }

    private var previous = PKDrawing()
    private var index: InkRegionIndex?
    private var tiles: [RenderTile: PageInkRaster] = [:]
    private(set) var rasterizedTiles = 0
    private(set) var preparedStrokes = 0

    private struct Comparison: Hashable {
        let old: [Int]
        let new: [Int]
    }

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
        // Préparation éphémère, partagée entre index et tuiles sales.
        var prepared: [Int: MaskedInkRaster.PreparedStroke] = [:]
        func preparation(_ i: Int) -> MaskedInkRaster.PreparedStroke {
            if let value = prepared[i] { return value }
            let value = MaskedInkRaster.prepare(strokes[i])
            prepared[i] = value
            preparedStrokes += 1
            return value
        }
        if sameScale, let current = index, old.count <= strokes.count,
           EditorInkEquality.same(previous, PKDrawing(strokes: Array(strokes.prefix(old.count)))) {
            next = current
            guard let changed = next.append((old.count..<strokes.count).map { preparation($0).bounds }) else { reset(); return nil }
            dirty = changed
        } else {
            guard next.append(strokes.indices.map { preparation($0).bounds }) != nil else { reset(); return nil }
            if sameScale, let current = index {
                // Undo, gomme, remplacement, réordre : comparaison exacte
                // des traits de chaque tuile, dans l'ordre historique.
                var comparisons: [Comparison: Bool] = [:]
                for (key, members) in next.members {
                    guard let prior = current.members[key], prior.count == members.count else {
                        dirty.insert(key)
                        continue
                    }
                    let pair = Comparison(old: prior, new: members)
                    let same: Bool
                    if let cached = comparisons[pair] { same = cached }
                    else {
                        same = EditorInkEquality.same(PKDrawing(strokes: prior.map { old[$0] }),
                                                      PKDrawing(strokes: members.map { strokes[$0] }))
                        comparisons[pair] = same
                    }
                    if !same { dirty.insert(key) }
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
            let nominalBytes = InkRegionIndex.tilePixels * InkRegionIndex.tilePixels * 4
            guard memoryBudget.canAcquire(nominalBytes) else { reset(); return nil }
            let local = members.map { preparation($0) }
            let image = autoreleasepool { MaskedInkRaster.image(prepared: local, rect: rect, scale: scale) }
            guard let cg = image.cgImage, cg.height > 0, cg.bytesPerRow <= Int.max / cg.height,
                  let lease = memoryBudget.acquire(cg.bytesPerRow * cg.height) else { reset(); return nil }
            updated[key] = PageInkRaster(image: image, rect: rect, resolution: scale, memoryLease: lease)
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
