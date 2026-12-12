#if !targetEnvironment(simulator)
import SwiftUI
import PencilKit
import Metal
import Observation

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor @Observable
final class MetalInkPageCache {
    struct Scene: Equatable {
        let scale: CGFloat
        let size: CGSize
        let revision: UInt64
    }
    struct Tile {
        let key: RenderTile
        let rect: CGRect
        let resource: MetalAnnotationResources.Texture
    }
    struct Snapshot {
        let scene: Scene
        let tiles: [Tile]
        var coverage: CGRect? = nil
    }
    private struct Request {
        let scene: Scene
        let drawing: PKDrawing
        let serial: UUID
        let transfers: MetalCommittedStrokeStore
        let viewport: CGRect
        let region: CGRect?
        let referenceTiles: [RenderTile: PageInkRaster]
    }
    private(set) var snapshot: Snapshot?
    private(set) var regionalSnapshot: Snapshot?
    private(set) var failedScene: Scene?
    @ObservationIgnored private var currentViewport: CGRect = .null
    @ObservationIgnored private var plannedRegion: CGRect?
    @ObservationIgnored private var lastScene: Scene?
    @ObservationIgnored private var failedRegion: CGRect?

    @discardableResult
    func updateViewport(_ viewport: CGRect) -> Bool {
        currentViewport = viewport
        return !RenderViewportRegion.covers(plannedRegion,viewport:viewport)
    }

    func visibleSnapshot(scene: Scene, viewport: CGRect) -> Snapshot? {
        if let full = snapshot, full.scene == scene {
            guard let region = RenderViewportRegion.coverage(viewport:viewport,page:scene.size,
                    scale:scene.scale,tileEdge:InkRegionIndex.tilePixels) else { return full }
            return Snapshot(scene:scene,tiles:full.tiles.filter { $0.rect.intersects(region) },coverage:region)
        }
        if let partial = regionalSnapshot, partial.scene == scene,
           RenderViewportRegion.covers(partial.coverage,viewport:viewport) { return partial }
        return nil
    }
    @ObservationIgnored private var cache: MetalInkTileCache?
    @ObservationIgnored private var previous = PKDrawing()
    @ObservationIgnored private var priorIndex: InkRegionIndex?
    @ObservationIgnored private var ids: [RenderTile: [UUID]] = [:]
    @ObservationIgnored private var sceneID = UUID()
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var serial = UUID()
    @ObservationIgnored private var worker: Task<Void, Never>?

    func schedule(scene: Scene, drawing: PKDrawing, transfers: MetalCommittedStrokeStore,
                  eligible: Bool, allowsWork: Bool, viewport: CGRect = .null,
                  referenceTiles: [InkRasterTile] = []) {
        currentViewport = viewport
        guard eligible, !drawing.strokes.isEmpty else { suspend(); return }
        let region = RenderViewportRegion.coverage(viewport:viewport,page:scene.size,
            scale:scene.scale,tileEdge:InkRegionIndex.tilePixels)
        // Un viewport hors budget ne devient jamais une demande pleine page.
        if !viewport.isNull && region == nil {
            plannedRegion = .null
            if pending != nil || worker != nil { serial = UUID(); pending = nil; worker?.cancel() }
            return
        }
        if regionalSnapshot?.scene != scene { regionalSnapshot = nil }
        if snapshot?.scene == scene ||
           (regionalSnapshot?.scene == scene &&
            RenderViewportRegion.covers(regionalSnapshot?.coverage,viewport:viewport)) {
            plannedRegion = snapshot?.scene == scene ? nil : regionalSnapshot?.coverage
            // Retour au niveau déjà prêt avant la fin de l'hystérésis.
            // Invalider le travail du niveau abandonné.
            if pending != nil || worker != nil { serial = UUID(); pending = nil; worker?.cancel() }
            return
        }
        if failedScene == scene && failedRegion == region { return }
        if !allowsWork {
            if pending != nil || worker != nil { serial = UUID(); pending = nil; worker?.cancel() }
            return
        }
        serial = UUID()
        failedScene = nil
        failedRegion = nil
        plannedRegion = region
        worker?.cancel()
        let exactReference = Dictionary(referenceTiles.compactMap { tile -> (RenderTile,PageInkRaster)? in
            guard tile.raster.resolution == scene.scale else { return nil }
            return (tile.key,tile.raster)
        },uniquingKeysWith:{ first,_ in first })
        pending = Request(scene: scene, drawing: drawing, serial: serial, transfers: transfers,
                          viewport: viewport, region: region, referenceTiles:exactReference)
        start()
    }

    func thumbnailSnapshot(matching drawing: PKDrawing, revision: UInt64) -> Snapshot? {
        guard let snapshot, snapshot.scene.revision == revision,
              EditorInkEquality.sameRendering(previous.strokes, drawing.strokes) else { return nil }
        return snapshot
    }

    func suspend() {
        failedScene = nil
        serial = UUID()
        pending = nil
        worker?.cancel()
        snapshot = nil
        regionalSnapshot = nil
        cache?.reset()
        cache = nil
        previous = PKDrawing()
        priorIndex = nil
        lastScene = nil
        plannedRegion = nil
        failedRegion = nil
        ids.removeAll()
        sceneID = UUID()
    }

    private func start() {
        guard worker == nil, pending != nil else { return }
        worker = Task(priority: .utility) { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { worker = nil; start() }
        while !Task.isCancelled, let request = pending {
            pending = nil
            do {
                if let old = lastScene, old.revision == request.scene.revision,
                   old.size == request.scene.size, old.scale != request.scene.scale {
                    try await Task.sleep(for: .milliseconds(500))
                }
                try Task.checkCancellation()
                try await build(request)
            }
            catch {
                if request.serial == serial {
                    suspend()
                    failedScene = request.scene
                    failedRegion = request.region
                    plannedRegion = request.region
                }
            }
        }
    }

    private func build(_ request: Request) async throws {
        guard request.serial == serial, let compositor = MetalAnnotationCompositor.shared,
              RenderEnergyEnvironment.shared.refreshMemoryHeadroom(device: compositor.device),
              var index = InkRegionIndex(scale: request.scene.scale, tileLimit: 1024, referenceLimit: 65_536) else { throw MetalInkTileCache.Failure.unavailable }
        let strokes = request.drawing.strokes
        let sameGeometry = lastScene?.scale == request.scene.scale && lastScene?.size == request.scene.size
        let old = previous.strokes
        let oldIndex = sameGeometry ? priorIndex : nil
        if let oldIndex, old.count <= strokes.count,
           EditorInkEquality.sameRendering(old, strokes.prefix(old.count)) {
            index = oldIndex
            guard index.append(strokes.dropFirst(old.count).map { MaskedInkRaster.bounds($0) }) != nil else {
                throw MetalInkTileCache.Failure.invalidGeometry
            }
        } else {
            guard index.append(strokes.map { MaskedInkRaster.bounds($0) }) != nil else {
                throw MetalInkTileCache.Failure.invalidGeometry
            }
        }
        // Un UUID par trait dans la séquence locale. Préserver le préfixe
        // exact même après suppression/déplacement d'un trait d'une autre tuile.
        var nextIDs: [RenderTile: [UUID]] = [:]
        let occupied = Set(index.members.keys)
        let requested = RenderViewportRegion.requestedKeys(occupied,region:request.region) { index.rect(for:$0) }
        for (key, members) in index.members where requested.contains(key) {
            let prior = oldIndex?.members[key] ?? []
            let priorIDs = sameGeometry ? ids[key] ?? [] : []
            var next: [UUID] = []
            if priorIDs.count == prior.count {
                for (a, b) in zip(prior, members) {
                    guard EditorInkEquality.sameRendering([old[a]], [strokes[b]]) else { break }
                    next.append(priorIDs[next.count])
                }
            }
            next.append(contentsOf: (next.count..<members.count).map { _ in UUID() })
            nextIDs[key] = next
        }
        let identity = sameGeometry ? sceneID : UUID()
        guard let delta = InkTileCachePlan.diff(previous: ids, next: nextIDs, sameScene: sameGeometry),
              let target = cache ?? MetalInkTileCache() else { throw MetalInkTileCache.Failure.invalidGeometry }
        cache = target
        // Éviction immédiate des tuiles distantes. Le snapshot affiché
        // conserve les leases strictement le temps du remplacement.
        target.retainOnly(requested)
        var needed: Set<Int> = []
        for change in delta.changes {
            guard let members = index.members[change.tile] else { continue }
            switch change.action {
            case .keep: break
            case .append(let first): needed.formUnion(members.dropFirst(first))
            case .rebuild: needed.formUnion(members)
            }
        }
        var direct: [Int: [RenderTile: [MetalAnnotationResources.Texture]]] = [:]
        for i in needed.sorted() {
            guard let entry = request.transfers.matching(strokes[i],scale: request.scene.scale) else { continue }
            let allowed = Set(index.members.compactMap { key, members in members.contains(i) ? key : nil })
            // Attendre le reçu final hors permis GPU. Ne jamais adopter
            // une couverture hors de l'empreinte indexée.
            if let result = await entry.resolve(), Set(result.keys).isSubset(of: allowed) {
                direct[i] = result
            }
            try Task.checkCancellation()
            guard request.serial == serial else { throw MetalInkTileCache.Failure.obsolete }
        }
        // Raster canonique groupé : un suffixe à l'ajout, une tuile entière
        // lors d'une mutation non additive. Aucun raster des tuiles intactes.
        // Les traits transférés restent R8 ; PencilKit est le repli de
        // fidélité uniquement pour les sources non transférées.
        let allKeys = Set(nextIDs.keys)
        let order = RenderViewportPriority.ordered(allKeys, viewport:currentViewport) { index.rect(for:$0) }
        let result = try await target.update(scene: identity, identities: nextIDs, priority: order,
            priorityProvider: { RenderViewportPriority.ordered(allKeys,viewport:self.currentViewport) { index.rect(for:$0) } },
            progress: { partial in
                guard self.serial == request.serial,
                      let region = RenderViewportRegion.coverage(viewport:self.currentViewport,page:request.scene.size,
                          scale:request.scene.scale,tileEdge:InkRegionIndex.tilePixels),
                      UnifiedPageCompositionPlan.covers(request.region,region:region,page:request.scene.size),
                      self.regionalSnapshot?.coverage != region || self.regionalSnapshot?.scene != request.scene,
                      let keys = RenderViewportRegion.completeKeys(required:occupied,ready:Set(partial.textures.keys),
                          region:region,rect:{ index.rect(for:$0) }), !keys.isEmpty else { return }
                let tiles = keys.sorted { ($0.y,$0.x) < ($1.y,$1.x) }.compactMap { key in
                    partial.textures[key].map { Tile(key:key,rect:index.rect(for:key),resource:$0) }
                }
                guard tiles.count == keys.count else { return }
                self.regionalSnapshot = Snapshot(scene:request.scene,tiles:tiles,coverage:region)
            }, adoptCompleteRaster:true) { key, first in
            guard self.serial == request.serial, let members = index.members[key], first < members.count else {
                throw MetalInkTileCache.Failure.obsolete
            }
            let rect = index.rect(for: key)
            let selected = Array(members.dropFirst(first))
            let manager = MetalAnnotationResources.shared
            // Le secours visible peut avoir déjà rasterisé exactement la
            // tuile de la même révision. Ne pas la recalculer une seconde
            // fois. Jamais sur un suffixe ou une couverture transférée.
            if first == 0, !selected.contains(where:{ direct[$0] != nil }),
               let reference = request.referenceTiles[key], reference.rect == rect,
               let texture = manager.ink(reference.image,device:compositor.device) {
                return [texture]
            }
            @MainActor func raster(_ list: [PKStroke]) throws -> MetalAnnotationResources.Texture {
                let image = autoreleasepool { MaskedInkRaster.image(PKDrawing(strokes: list), rect: rect, scale: index.scale) }
                guard let texture = manager.ink(image, device: compositor.device) else { throw MetalInkTileCache.Failure.budget }
                return texture
            }
            // Conserver l'ordre exact : groupes non masqués, puis chaque
            // trait masqué isolé. Le shader clippe sa source avant fusion.
            // Une géométrie refusée reste sur le raster canonique.
            if !selected.contains(where: { direct[$0] != nil || MaskedInkRaster.hasMask(strokes[$0]) }) {
                return [try raster(selected.map { strokes[$0] })]
            }
            let maskedCount = selected.filter { MaskedInkRaster.hasMask(strokes[$0]) }.count
            var layers: [MetalAnnotationResources.Texture] = []
            var plain: [PKStroke] = []
            @MainActor func flush() throws {
                if !plain.isEmpty { layers.append(try raster(plain)); plain.removeAll(keepingCapacity: true) }
            }
            for i in selected {
                let stroke = strokes[i]
                if let transferred = direct[i] {
                    try flush()
                    // Sous-tuiles absentes = transparence, pas de raster CPU.
                    layers.append(contentsOf: transferred[key] ?? [])
                    continue
                }
                if maskedCount > 8 { plain.append(stroke); continue }
                let prepared = MaskedInkRaster.prepare(stroke)
                if !prepared.masked { plain.append(stroke); continue }
                try flush()
                guard let unmasked = prepared.unmasked, let mask = prepared.pageMask else {
                    layers.append(try raster([stroke])); continue
                }
                let raw = try raster([unmasked])
                if let clipped = manager.persistentlyMasked(raw, path: mask, rect: rect,
                                                            scale: index.scale, device: compositor.device) {
                    layers.append(clipped)
                } else { layers.append(try raster([stroke])) }
            }
            try flush()
            return layers
        }
        guard serial == request.serial else { throw MetalInkTileCache.Failure.obsolete }
        let tiles = result.textures.keys.sorted { ($0.y, $0.x) < ($1.y, $1.x) }.compactMap { key -> Tile? in
            result.textures[key].map { Tile(key: key, rect: index.rect(for: key), resource: $0) }
        }
        guard tiles.count == nextIDs.count else { throw MetalInkTileCache.Failure.invalidGeometry }
        previous = request.drawing
        priorIndex = index
        ids = nextIDs
        sceneID = identity
        lastScene = request.scene
        if requested == occupied {
            snapshot = Snapshot(scene:request.scene,tiles:tiles)
            regionalSnapshot = nil
            plannedRegion = nil
        } else {
            snapshot = nil
            regionalSnapshot = Snapshot(scene:request.scene,tiles:tiles,coverage:request.region)
        }
    }
}

/// Présentation de toutes les tuiles exactes dans un seul drawable recadré.
/// Le fallback natif ou régional reste visible avant le double reçu.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalCachedInkPlane<Fallback: View>: View {
    let source: PageMarkerSource
    let size: CGSize
    var native = false
    @ViewBuilder let fallback: () -> Fallback
    private var cache: MetalInkPageCache { source.metalInkPageCache }
    @Environment(\.scenePhase) private var phase
    private let energy = RenderEnergyEnvironment.shared

    private struct Demand: Equatable {
        let scene: MetalInkPageCache.Scene
        let eligible: Bool
        let allowsWork: Bool
    }

    var body: some View {
        let scene = MetalInkPageCache.Scene(scale: source.metalInkScale, size: size, revision: source.writingRevision)
        let eligible = phase == .active && energy.profile.allowed && source.markerVisible
        let demand = Demand(scene: scene, eligible: eligible, allowsWork: source.markerWorkAllowed)
        let presentation = eligible ? cache.visibleSnapshot(scene:scene,viewport:source.markerViewport) : nil
        let tiles = presentation?.tiles
        let bounds = tiles?.reduce(CGRect.null) { $0.union($1.rect) } ?? .null
        let request: MetalPlaneRequest? = if let tiles, !tiles.isEmpty, !bounds.isNull, !bounds.isEmpty {
            MetalPlaneRequest(kind: .ink, size: bounds.size, scale: scene.scale,
                inputs: tiles.map { .resource($0.resource, $0.rect) }, erasure: source.erasure,
                origin: bounds.origin, interactive: source.erasure != nil,
                coveredViewport:presentation?.coverage)
        } else { nil }

        ZStack(alignment: .topLeading) {
            Color.clear
            if !native, !source.metalAppendPending, !source.metalInkExact {
                fallback()
                    .onAppear { source.onCompositeFallbackMounted?() }
            }
            // Toujours le même hôte à la taille de la page : ne jamais
            // démonter le dernier drawable sur un snapshot en construction.
            MetalAtomicInkHost(source: source, native: native, request: request,
                               revision: scene.revision, eligible: eligible,
                               allowsWork: source.markerWorkAllowed || source.erasure != nil)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .onAppear { source.thumbnailInkCache = cache }
        .onChange(of: demand, initial: true) { _, next in
            if !next.eligible {
                source.invalidateMetalInk()
                source.clearMetalStrokeTransfers()
            }
            cache.schedule(scene: next.scene, drawing: source.committedWriting, transfers: source.metalStrokeTransfers,
                           eligible: next.eligible, allowsWork: next.allowsWork, viewport: source.markerViewport,
                           referenceTiles:source.writingTiles ?? [])
        }
        .onChange(of: source.markerViewport) { _, viewport in
            if cache.updateViewport(viewport), eligible, source.markerWorkAllowed {
                cache.schedule(scene:scene,drawing:source.committedWriting,transfers:source.metalStrokeTransfers,
                               eligible:true,allowsWork:true,viewport:viewport,
                               referenceTiles:source.writingTiles ?? [])
            }
        }
        .onChange(of: cache.failedScene) { _, failed in
            if failed == scene { source.invalidateMetalInk() }
        }
        .onChange(of: energy.pressureEpoch) { _, _ in
            source.invalidateMetalInk()
            source.clearMetalStrokeTransfers()
            cache.suspend()
        }
        .onDisappear {
            // Le changement de plan réutilise le même cache. Seule la
            // sortie effective de la page / scène libère ses ressources.
            if native != source.needsComposite {
                if source.thumbnailInkCache === cache { source.thumbnailInkCache = nil }
                cache.suspend()
                source.invalidateMetalInk()
            }
        }
        .allowsHitTesting(false)
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalNativeInkHost: View {
    let source: PageMarkerSource
    var body: some View {
        GeometryReader { geometry in
            if !source.needsComposite {
                MetalCachedInkPlane(source: source, size: geometry.size, native: true) { Color.clear }
            } else { Color.clear }
        }
        .allowsHitTesting(false)
    }
}
#endif
