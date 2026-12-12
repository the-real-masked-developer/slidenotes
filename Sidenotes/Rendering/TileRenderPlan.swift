import Foundation
import CoreGraphics

/// Repère entier en pixels de rendu, indépendant de UIKit et du stockage.
struct RenderTile: Hashable, Sendable {
    let x: Int
    let y: Int
}

struct RenderTileAddress: Hashable, Sendable {
    let page: UUID
    /// Change avec la résolution, l'espace couleur ou la géométrie.
    let scene: UUID
    let tile: RenderTile
}

struct RenderTileGrid: Sendable {
    let width: Int
    let height: Int
    let edge: Int

    init?(width: Int, height: Int, edge: Int = 256) {
        guard (1...16384).contains(width), (1...16384).contains(height),
              (64...1024).contains(edge) else { return nil }
        self.width = width
        self.height = height
        self.edge = edge
    }

    var extent: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    func rect(for tile: RenderTile) -> CGRect? {
        guard tile.x >= 0, tile.y >= 0,
              tile.x < (width + edge - 1) / edge,
              tile.y < (height + edge - 1) / edge else { return nil }
        let x = tile.x * edge, y = tile.y * edge
        return CGRect(x: x, y: y, width: min(edge, width - x), height: min(edge, height - y))
    }

    func tiles(intersecting region: CGRect) -> Set<RenderTile> {
        guard !region.isNull, !region.isInfinite, region.width > 0, region.height > 0,
              region.minX.isFinite, region.minY.isFinite,
              region.maxX.isFinite, region.maxY.isFinite else { return [] }
        let clipped = extent.intersection(region)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return [] }
        let left = Int(floor(clipped.minX / CGFloat(edge)))
        let top = Int(floor(clipped.minY / CGFloat(edge)))
        let right = Int(ceil(clipped.maxX / CGFloat(edge))) - 1
        let bottom = Int(ceil(clipped.maxY / CGFloat(edge))) - 1
        var result: Set<RenderTile> = []
        for y in top...bottom {
            for x in left...right { result.insert(.init(x: x, y: y)) }
        }
        return result
    }

    /// Les anciennes et nouvelles empreintes sont invalidées séparément :
    /// déplacer un objet loin ne salit pas toutes les tuiles entre les deux.
    func changed(from old: CGRect?, to new: CGRect?, padding: CGFloat) -> Set<RenderTile> {
        guard padding.isFinite, padding >= 0 else { return tiles(intersecting: extent) }
        var result: Set<RenderTile> = []
        for region in [old, new].compactMap({ $0 }) {
            if region.isNull || region.isInfinite ||
                !region.minX.isFinite || !region.minY.isFinite ||
                !region.maxX.isFinite || !region.maxY.isFinite {
                return tiles(intersecting: extent)
            }
            result.formUnion(tiles(intersecting: region.insetBy(dx: -padding, dy: -padding)))
        }
        return result
    }
}

/// Demande de rendu déterministe : aucune horloge, tâche ou polling.
/// Un seul lot en vol ; une mutation plus récente ne peut être confirmée
/// par le retour d'une commande GPU obsolète.
struct RenderDemand: Sendable {
    struct Batch: Equatable, Sendable {
        let id: UUID
        let versions: [RenderTileAddress: UInt64]
    }

    private(set) var visible: Set<RenderTileAddress> = []
    private(set) var active = true
    private var generation: UInt64 = 0
    private var pending: [RenderTileAddress: UInt64] = [:]
    private var inFlight: Batch?
    var hasWork: Bool {
        active && inFlight == nil && pending.keys.contains { visible.contains($0) }
    }
    var isBusy: Bool { inFlight != nil }

    mutating func setVisible(_ next: Set<RenderTileAddress>) {
        let entering = next.subtracting(visible)
        let leaving = visible.subtracting(next)
        visible = next
        // Une page hors écran peut être complètement reconstruite à son
        // retour. Ne pas conserver une liste infinie de pages sales.
        for key in leaving { pending.removeValue(forKey: key) }
        invalidate(entering)
    }

    mutating func invalidate(_ keys: Set<RenderTileAddress>) {
        let affected = keys.intersection(visible)
        guard !affected.isEmpty else { return }
        generation &+= 1
        for key in affected { pending[key] = generation }
    }

    mutating func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        // Tout lot précédemment en vol devient obsolète.
        invalidate(visible)
    }

    func isDirty(_ key: RenderTileAddress) -> Bool { pending[key] != nil }

    mutating func begin(maxTiles: Int, priority: Set<RenderTileAddress> = []) -> Batch? {
        guard hasWork, maxTiles > 0 else { return nil }
        // Limite bornée et ordre stable pour faciliter la reproduction.
        let keys = pending.keys.filter { visible.contains($0) }.sorted {
            if priority.contains($0) != priority.contains($1) { return priority.contains($0) }
            if $0.page != $1.page { return $0.page.uuidString < $1.page.uuidString }
            if $0.scene != $1.scene { return $0.scene.uuidString < $1.scene.uuidString }
            if $0.tile.y != $1.tile.y { return $0.tile.y < $1.tile.y }
            return $0.tile.x < $1.tile.x
        }
        let versions = Dictionary(uniqueKeysWithValues: keys.prefix(maxTiles).compactMap { key in
            pending[key].map { (key, $0) }
        })
        let batch = Batch(id: UUID(), versions: versions)
        inFlight = batch
        return batch
    }

    /// N'accepte que les résultats toujours demandés. Les erreurs et
    /// invalidations intervenues pendant le GPU restent en attente.
    mutating func complete(_ batch: Batch, succeeded: Set<RenderTileAddress>) -> Set<RenderTileAddress> {
        guard inFlight == batch else { return [] }
        inFlight = nil
        guard active else { return [] }
        var accepted: Set<RenderTileAddress> = []
        for (key, version) in batch.versions where succeeded.contains(key) {
            guard visible.contains(key), pending[key] == version else { continue }
            pending.removeValue(forKey: key)
            accepted.insert(key)
        }
        return accepted
    }
}

/// Index dérivé des couvertures ; ne stocke ni trait ni ressource graphique.
/// Un append ne visite pas le préfixe de la scène.
struct MarkerTileIndex: Sendable {
    private(set) var byTile: [RenderTile: [Int]] = [:]
    private(set) var count = 0

    mutating func append(_ bounds: [CGRect], grid: RenderTileGrid, scale: CGFloat) -> Set<RenderTile>? {
        guard scale.isFinite, scale > 0 else { return nil }
        var additions: [(Int, Set<RenderTile>)] = []
        for (offset, rect) in bounds.enumerated() {
            if rect.isNull || rect.isEmpty { continue }
            let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                                width: rect.width * scale, height: rect.height * scale)
            guard pixels.minX.isFinite, pixels.minY.isFinite,
                  pixels.maxX.isFinite, pixels.maxY.isFinite else { return nil }
            let tiles = grid.tiles(intersecting: pixels.insetBy(dx: -2, dy: -2))
            additions.append((count + offset, tiles))
        }
        var changed: Set<RenderTile> = []
        for (index, tiles) in additions {
            for tile in tiles { byTile[tile, default: []].append(index) }
            changed.formUnion(tiles)
        }
        count += bounds.count
        return changed
    }
}

/// Priorité viewport déterministe : visible, marge, reste de la page.
/// Aucun tile n'est supprimé de la demande à cause de cette priorité.
enum RenderViewportPriority {
    static func rank(_ rect: CGRect, viewport: CGRect) -> Int {
        guard !viewport.isNull, !viewport.isEmpty else { return 2 }
        let visible = rect.intersection(viewport)
        if !visible.isNull, !visible.isEmpty { return 0 }
        let overscan = rect.intersection(viewport.insetBy(dx: -viewport.width/2, dy: -viewport.height/2))
        if !overscan.isNull, !overscan.isEmpty { return 1 }
        return 2
    }
    static func ordered(_ keys: Set<RenderTile>, viewport: CGRect, rect: (RenderTile) -> CGRect?) -> [RenderTile] {
        keys.sorted { a,b in
            let x = rect(a).map { rank($0, viewport: viewport) } ?? 2
            let y = rect(b).map { rank($0, viewport: viewport) } ?? 2
            return x == y ? (a.y,a.x) < (b.y,b.x) : x < y
        }
    }
}


/// Région présentable indépendante de la révision du contenu. La marge
/// est un préchargement, jamais un prétexte pour réduire la résolution.
/// Aligner sur la grille évite les nouvelles demandes à chaque pixel.
enum RenderViewportRegion {
    static func coverage(viewport: CGRect, page: CGSize, scale: CGFloat, tileEdge: Int) -> CGRect? {
        guard scale.isFinite, scale >= 0.125, scale <= 8,
              page.width.isFinite, page.height.isFinite, page.width > 0, page.height > 0,
              (64...1024).contains(tileEdge), !viewport.isNull, !viewport.isEmpty,
              [viewport.minX,viewport.minY,viewport.maxX,viewport.maxY].allSatisfy({ $0.isFinite })
              else { return nil }
        let pageRect = CGRect(origin:.zero,size:page)
        let visible = viewport.intersection(pageRect)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        let step = CGFloat(tileEdge)/scale
        for margin in [CGFloat(0.25),0] {
            let r = visible.insetBy(dx:-visible.width*margin,dy:-visible.height*margin).intersection(pageRect)
            let x0 = floor(r.minX/step)*step, y0 = floor(r.minY/step)*step
            let x1 = ceil(r.maxX/step)*step, y1 = ceil(r.maxY/step)*step
            let result = CGRect(x:x0,y:y0,width:x1-x0,height:y1-y0)
            let w = (result.width*scale).rounded(), h = (result.height*scale).rounded()
            if w > 0, h > 0, w <= 4096, h <= 4096, w*h <= 8_000_000,
               result.insetBy(dx:-0.000001,dy:-0.000001).contains(visible) { return result }
        }
        return nil
    }

    static func covers(_ region: CGRect?, viewport: CGRect) -> Bool {
        guard let region else { return true }  // snapshot de page complète
        guard !viewport.isNull, !viewport.isEmpty else { return false }
        return region.insetBy(dx:-0.000001,dy:-0.000001).contains(viewport)
    }

    /// nil signifie une demande intégrale explicite (test/export).
    /// Une région réelle ne demande jamais les tuiles distantes.
    static func requestedKeys(_ occupied: Set<RenderTile>, region: CGRect?,
                              rect: (RenderTile) -> CGRect?) -> Set<RenderTile> {
        guard let region else { return occupied }
        return Set(occupied.filter { key in
            guard let r = rect(key) else { return false }
            let intersection = r.intersection(region)
            return !intersection.isNull && !intersection.isEmpty
        })
    }

    static func completeKeys(required: Set<RenderTile>, ready: Set<RenderTile>,
                             region: CGRect, rect: (RenderTile) -> CGRect?) -> Set<RenderTile>? {
        let local = requestedKeys(required,region:region,rect:rect)
        return local.isSubset(of:ready) ? local : nil
    }
}

/// Un snapshot régional de l'encre ou du facteur doit couvrir tout le
/// crop du compositor, pas seulement le centre actuellement visible.
enum UnifiedPageCompositionPlan {
    /// Le produit d'une largeur alignée par son échelle peut dépasser
    /// l'entier d'un ulp. Éviter la ligne supplémentaire et le resampling.
    static func pixelCeiling(_ pixels: CGFloat) -> CGFloat {
        guard pixels.isFinite else { return pixels }
        let nearest = pixels.rounded()
        return abs(nearest-pixels) <= 0.000001 ? nearest : ceil(pixels)
    }

    static func covers(_ coverage: CGRect?, region: CGRect, page: CGSize) -> Bool {
        guard page.width.isFinite, page.height.isFinite, page.width > 0, page.height > 0,
              !region.isNull, !region.isEmpty else { return false }
        let needed = region.intersection(CGRect(origin: .zero, size: page))
        guard !needed.isNull, !needed.isEmpty else { return false }
        return RenderViewportRegion.covers(coverage, viewport: needed)
    }
}

/// Réduction entière des tuiles 512 px vers une grille commune de
/// miniature. Chaque pixel de sortie appartient à une seule tuile :
/// pas de recouvrement, de jointure ou de trou de rééchantillonnage.
struct InkThumbnailReductionPlan: Equatable, Sendable {
    let origin: RenderTile
    let divisor: Int
    let tileEdge: Int
    let width: Int
    let height: Int
    let scale: CGFloat
    var rect: CGRect {
        CGRect(x: CGFloat(origin.x * tileEdge) / scale,
               y: CGFloat(origin.y * tileEdge) / scale,
               width: CGFloat(width * divisor) / scale,
               height: CGFloat(height * divisor) / scale)
    }

    init?(keys: Set<RenderTile>, scale: CGFloat, target: CGFloat = 0.45, tileEdge: Int = 512) {
        guard scale.isFinite, target.isFinite, scale >= target * 2, target > 0,
              scale <= 8, (1...40).contains(keys.count), tileEdge == 512,
              keys.allSatisfy({ (-100_000...100_000).contains($0.x) && (-100_000...100_000).contains($0.y) }),
              let minX = keys.map(\.x).min(), let minY = keys.map(\.y).min(),
              let maxX = keys.map(\.x).max(), let maxY = keys.map(\.y).max() else { return nil }
        var factor = 2
        while factor < 16, scale / CGFloat(factor * 2) >= target { factor *= 2 }
        let edge = tileEdge / factor
        let w = (maxX - minX + 1) * edge, h = (maxY - minY + 1) * edge
        guard w > 0, h > 0, w <= 2048, h <= 2048, w * h <= 1_200_000 else { return nil }
        self.origin = .init(x: minX, y: minY)
        self.divisor = factor
        self.tileEdge = tileEdge
        self.width = w
        self.height = h
        self.scale = scale
    }

    func offset(_ key: RenderTile) -> (x: Int, y: Int)? {
        let edge = tileEdge / divisor
        guard (-100_000...100_000).contains(key.x), (-100_000...100_000).contains(key.y) else { return nil }
        let x = (key.x - origin.x) * edge, y = (key.y - origin.y) * edge
        guard x >= 0, y >= 0, x + edge <= width, y + edge <= height else { return nil }
        return (x,y)
    }
}
