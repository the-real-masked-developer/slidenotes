import Foundation
import CoreGraphics

/// Positions et rayons optiques dans le repère pixel du viewport courant.
/// Le modèle PencilKit n'est jamais modifié par ce plan dérivé.
struct LiveStrokePoint: Equatable, Sendable {
    let value: SIMD4<Float>

    init?(x: Float, y: Float, radius: Float) {
        guard x.isFinite, y.isFinite, radius.isFinite, radius > 0,
              abs(x) <= 1_000_000, abs(y) <= 1_000_000, radius <= 16_384 else { return nil }
        value = SIMD4(x, y, radius, 0)
    }

    init?(point: CGPoint, opticalWidth: CGFloat, scale: CGFloat, origin: CGPoint = .zero) {
        guard scale.isFinite, scale > 0 else { return nil }
        self.init(x: Float((point.x - origin.x) * scale),
                  y: Float((point.y - origin.y) * scale),
                  radius: Float(opticalWidth * scale / 2))
    }
}

/// ABI Metal : deux float4, x/y/rayon/padding. Une primitive dégénérée
/// représente un point isolé. Le shader calcule l'union des disques le
/// long du segment, y compris les rayons variables.
struct LiveStrokeSegment: Equatable, Sendable {
    let start: SIMD4<Float>
    let end: SIMD4<Float>

    init(_ a: LiveStrokePoint, _ b: LiveStrokePoint) {
        start = a.value
        end = b.value
    }

    var bounds: CGRect {
        let x0 = min(start.x - start.z, end.x - end.z)
        let y0 = min(start.y - start.z, end.y - end.z)
        let x1 = max(start.x + start.z, end.x + end.z)
        let y1 = max(start.y + start.z, end.y + end.z)
        return CGRect(x: CGFloat(x0), y: CGFloat(y0),
                      width: CGFloat(x1 - x0), height: CGFloat(y1 - y0))
            .insetBy(dx: -1, dy: -1)
    }
}

/// Ne reçoit que les points nouvellement stabilisés et la queue actuelle.
/// Une mise à jour sans changement ne produit aucune demande. L'ancienne
/// queue est invalidée séparément ; aucune traversée du préfixe historique.
struct LiveStrokePlan: Sendable {
    struct TileUpdate: Equatable, Sendable {
        let tile: RenderTile
        let append: [LiveStrokeSegment]
        let tail: [LiveStrokeSegment]
    }

    let grid: RenderTileGrid
    private(set) var settledCount = 0
    private(set) var lastStable: LiveStrokePoint?
    private var previousTail: [LiveStrokePoint] = []
    private var tailTiles: Set<RenderTile> = []

    init(grid: RenderTileGrid) { self.grid = grid }

    /// En cas de refus, le plan reste identique : le caller peut garder le
    /// rendu de référence, sans accepter un morceau de geste tronqué.
    mutating func update(appending points: [LiveStrokePoint],
                         tail: [LiveStrokePoint]) -> [TileUpdate]? {
        guard points.count <= 4096, tail.count <= 64,
              settledCount <= Int.max - points.count else { return nil }
        if points.isEmpty && tail == previousTail { return [] }
        var stable = lastStable
        var added: [RenderTile: [LiveStrokeSegment]] = [:]
        var provisional: [RenderTile: [LiveStrokeSegment]] = [:]
        var references = 0

        func insert(_ segment: LiveStrokeSegment,
                    into map: inout [RenderTile: [LiveStrokeSegment]]) -> Bool {
            let keys = grid.tiles(intersecting: segment.bounds)
            guard keys.count <= 256, references <= 8192 - keys.count else { return false }
            references += keys.count
            for key in keys {
                guard (map[key]?.count ?? 0) < 1024 else { return false }
                map[key, default: []].append(segment)
                guard map.count <= 256 else { return false }
            }
            return true
        }

        for point in points {
            guard insert(LiveStrokeSegment(stable ?? point, point), into: &added) else { return nil }
            stable = point
        }
        var anchor = stable
        for point in tail {
            guard insert(LiveStrokeSegment(anchor ?? point, point), into: &provisional) else { return nil }
            anchor = point
        }

        let newTail = Set(provisional.keys)
        let dirty = Set(added.keys).union(tailTiles).union(newTail)
        guard dirty.count <= 256 else { return nil }
        let updates = dirty.sorted { ($0.y, $0.x) < ($1.y, $1.x) }.map {
            TileUpdate(tile: $0, append: added[$0] ?? [], tail: provisional[$0] ?? [])
        }
        settledCount += points.count
        lastStable = stable
        previousTail = tail
        tailTiles = newTail
        return updates
    }
}


/// Coalescence du producteur interactif et du GPU : les segments stabilisés
/// ne sont jamais perdus ni doublés quand plusieurs frames arrivent pendant
/// le même envoi. Seule la dernière queue compte. Le caller possède le
/// fallback et appelle complete uniquement après la confirmation GPU.
struct LiveStrokeFeed: Sendable {
    struct Batch: Equatable, Sendable {
        let id: UUID
        let settled: [LiveStrokePoint]
        let tail: [LiveStrokePoint]
    }

    private var pending: [LiveStrokePoint] = []
    private var latestTail: [LiveStrokePoint] = []
    private var confirmedTail: [LiveStrokePoint] = []
    private var inFlight: Batch?
    private(set) var confirmedCount = 0
    private(set) var failed = false

    var hasWork: Bool {
        !failed && inFlight == nil && (!pending.isEmpty || latestTail != confirmedTail)
    }

    /// Une saturation impose le repli du geste entier, jamais un échantillonnage
    /// dégradé. Aucune relance ni accumulation infinie en cas de GPU bloqué.
    mutating func offer(appending points: [LiveStrokePoint], tail: [LiveStrokePoint]) -> Bool {
        guard !failed else { return false }
        guard points.count <= 4096, pending.count <= 4096 - points.count, tail.count <= 64 else {
            fail()
            return false
        }
        pending.append(contentsOf: points)
        latestTail = tail
        return true
    }

    mutating func begin() -> Batch? {
        guard hasWork else { return nil }
        let batch = Batch(id: UUID(), settled: pending, tail: latestTail)
        pending.removeAll(keepingCapacity: true)
        inFlight = batch
        return batch
    }

    @discardableResult
    mutating func complete(_ batch: Batch, succeeded: Bool) -> Bool {
        guard !failed, inFlight?.id == batch.id else { return false }
        guard succeeded, confirmedCount <= Int.max - batch.settled.count else {
            fail()
            return false
        }
        inFlight = nil
        confirmedCount += batch.settled.count
        confirmedTail = batch.tail
        return true
    }

    mutating func reset() { self = Self() }

    private mutating func fail() {
        failed = true
        pending.removeAll()
        latestTail.removeAll()
        confirmedTail.removeAll()
        inFlight = nil
    }
}


/// Présentation limitée au trait, dans le repère pixel fixe du viewport.
/// Une marge d'une tuile évite les réallocations à chaque franchissement
/// de frontière. Ne rétrécit pas pendant le geste (pas de flash de resize).
enum LiveStrokePresentationCrop {
    static func rect(for tiles: [RenderTile], grid: RenderTileGrid,
                     previous: CGRect?) -> CGRect? {
        var needed = CGRect.null
        for key in tiles {
            guard let rect = grid.rect(for: key) else { return nil }
            needed = needed.union(rect)
        }
        if needed.isNull { return previous }
        if let previous, previous.contains(needed) { return previous }
        let edge = CGFloat(grid.edge)
        let expanded = needed.insetBy(dx: -edge, dy: -edge).intersection(grid.extent)
        return previous.map { $0.union(expanded) } ?? expanded
    }
}
