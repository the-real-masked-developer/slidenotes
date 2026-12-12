#if !targetEnvironment(simulator)
import SwiftUI
import CoreGraphics
import CoreFoundation
import Metal
import Observation

/// Identité du facteur VALIDÉ ; aucune dépendance au trait en cours.
@available(iOS 26.0, macCatalyst 26.0, *)
struct MarkerMetalScene: Equatable {
    let page: UUID
    let size: CGSize
    let scale: CGFloat
    let dark: Bool
    let revision: UInt64
    var epoch: UInt64 = 0

    /// Un facteur ancien n'est présentable qu'après des ajouts exacts.
    /// La résolution peut être différente pendant un zoom.
    func isPresentablePrefix(of next: Self, count: Int, total: Int) -> Bool {
        page == next.page && size == next.size && dark == next.dark &&
            epoch == next.epoch && revision <= next.revision &&
            count >= 0 && count <= total
    }

    func sameGeometry(as other: Self) -> Bool {
        page == other.page && size == other.size && scale == other.scale && dark == other.dark
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor @Observable
final class MarkerMetalPageCache {
    struct Snapshot {
        let scene: MarkerMetalScene
        let tiles: [MetalPlaneTile]
        let paintCount: Int
        var coverage: CGRect? = nil
    }
    private struct Request {
        let scene: MarkerMetalScene
        let paints: [PageMarkerSource.Paint]
        let appendedFrom: (revision: UInt64, index: Int)?
        let serial: UInt64
        let viewport: CGRect
        let transfers: [Int: MetalCommittedStrokeTransfer]
        let region: CGRect?
    }
    private enum Failure: Error { case unavailable, invalidGeometry, budget, incomplete, obsolete }

    private(set) var snapshot: Snapshot?
    private(set) var regionalSnapshot: Snapshot?
    @ObservationIgnored private var currentViewport: CGRect = .null
    @ObservationIgnored private var plannedRegion: CGRect?
    @ObservationIgnored private var failedScene: MarkerMetalScene?
    @ObservationIgnored private var failedRegion: CGRect?
    @discardableResult
    func updateViewport(_ viewport: CGRect) -> Bool {
        currentViewport = viewport
        return !RenderViewportRegion.covers(plannedRegion,viewport:viewport)
    }

    func visibleSnapshot(scene: MarkerMetalScene,viewport: CGRect,total:Int) -> Snapshot? {
        if let regional = regionalSnapshot,
           regional.scene.isPresentablePrefix(of:scene,count:regional.paintCount,total:total),
           RenderViewportRegion.covers(regional.coverage,viewport:viewport) { return regional }
        guard let full = snapshot, full.scene.isPresentablePrefix(of:scene,count:full.paintCount,total:total)
              else { return nil }
        guard let region = RenderViewportRegion.coverage(viewport:viewport,page:full.scene.size,
            scale:full.scene.scale,tileEdge:LiveStrokeCacheTransfer.liveEdge) else { return full }
        return Snapshot(scene:full.scene,tiles:full.tiles.filter { $0.rect.intersects(region) },
                        paintCount:full.paintCount,coverage:region)
    }

    @ObservationIgnored private var renderer: Metal4TileRenderer?
    @ObservationIgnored private var sceneID = UUID()
    @ObservationIgnored private var index = MarkerTileIndex()
    @ObservationIgnored private var committedPaints: [PageMarkerSource.Paint] = []
    @ObservationIgnored private var images: [RenderTile: (version: UInt64, image: MarkerFactorImage)] = [:]
    @ObservationIgnored private var previousScene: MarkerMetalScene?
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var serial: UInt64 = 0
    @ObservationIgnored var tileBatch = 2
    @ObservationIgnored var coverageLimit = 24 * 1024 * 1024
    @ObservationIgnored private var worker: Task<Void, Never>?

    /// Diagnostics de validation : aucune observation ou instrumentation
    /// périodique en production.
    var gpuSubmissions: Int { renderer?.submissions ?? 0 }
    func awaitIdle() async { await worker?.value }

    func currentTiles(for scene: MarkerMetalScene) -> [MetalPlaneTile]? {
        guard let snapshot, snapshot.scene == scene else { return nil }
        return snapshot.tiles
    }

    /// Chemin de référence pour les tests de parité. La présentation Metal
    /// utilise directement les textures et ne crée pas ces UIImage.
    func currentImages(for scene: MarkerMetalScene) -> [MarkerFactorImage]? {
        guard let tiles = currentTiles(for: scene) else { return nil }
        let result = tiles.compactMap { image(for: $0, scale: scene.scale) }
        return result.count == tiles.count ? result : nil
    }

    func image(for tile: MetalPlaneTile, scale: CGFloat) -> MarkerFactorImage? {
        if let cached = images[tile.key], cached.version == tile.version { return cached.image }
        guard let surface = tile.resource.surface, let cg = surface.image() else { return nil }
        let image = MarkerFactorImage(image: UIImage(cgImage: cg, scale: scale, orientation: .up), rect: tile.rect)
        images[tile.key] = (tile.version, image)
        return image
    }

    /// Une seule tâche par page, créée par les événements. Si un geste
    /// démarre, ne pas lancer de travail secondaire. Garder la présentation
    /// validée tant que sa révision est exacte.
    func schedule(scene: MarkerMetalScene, paints: [PageMarkerSource.Paint],
                  appendedFrom: (revision: UInt64, index: Int)?,
                  eligible: Bool, allowsWork: Bool, viewport: CGRect = .null,
                  transfers: [Int: MetalCommittedStrokeTransfer] = [:]) {
        currentViewport = viewport
        if let regional = regionalSnapshot,
           !regional.scene.isPresentablePrefix(of:scene,count:regional.paintCount,total:paints.count) {
            regionalSnapshot = nil
        }
        guard eligible, !paints.isEmpty else { suspend(); return }
        guard allowsWork else {
            if pending != nil || worker != nil {
                serial &+= 1
                pending = nil
                worker?.cancel()
            }
            return
        }
        let region = RenderViewportRegion.coverage(viewport:viewport,page:scene.size,
            scale:scene.scale,tileEdge:LiveStrokeCacheTransfer.liveEdge)
        if !viewport.isNull && region == nil {
            plannedRegion = .null
            if pending != nil || worker != nil { serial &+= 1; pending = nil; worker?.cancel() }
            return
        }
        if snapshot?.scene == scene ||
           (regionalSnapshot?.scene == scene &&
            RenderViewportRegion.covers(regionalSnapshot?.coverage,viewport:viewport)) {
            plannedRegion = snapshot?.scene == scene ? nil : regionalSnapshot?.coverage
            if pending != nil || worker != nil { serial &+= 1; pending = nil; worker?.cancel() }
            return
        }
        if failedScene == scene && failedRegion == region { return }
        failedScene = nil
        failedRegion = nil
        plannedRegion = region
        // Garder les calques stables masqués pendant la reconstruction.
        // Seule la révision exacte est affichable.
        worker?.cancel()
        serial &+= 1
        pending = Request(scene: scene, paints: paints, appendedFrom: appendedFrom, serial: serial, viewport: viewport,
                          transfers: transfers,region:region)
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard worker == nil, pending != nil else { return }
        worker = Task(priority: .utility) { [weak self] in await self?.drain() }
    }

    func suspend() {
        serial &+= 1
        pending = nil
        worker?.cancel()
        snapshot = nil
        regionalSnapshot = nil
        plannedRegion = nil
        failedScene = nil
        failedRegion = nil
        resetResources()
    }

    private func resetResources() {
        renderer?.setActive(false)
        renderer = nil
        previousScene = nil
        index = MarkerTileIndex()
        committedPaints.removeAll()
        images.removeAll()
        sceneID = UUID()
    }

    private func drain() async {
        defer { worker = nil; startIfNeeded() }
        while !Task.isCancelled, let request = pending {
            pending = nil
            do {
                if let old = previousScene, old.page == request.scene.page,
                   old.revision == request.scene.revision, old.size == request.scene.size,
                   old.dark == request.scene.dark, old.scale != request.scene.scale {
                    try await Task.sleep(for: .milliseconds(500))
                }
                try Task.checkCancellation()
                try await build(request)
            } catch {
                // Un niveau annulé ne doit pas détruire une image encore
                // exacte ni les ressources demandées par un événement récent.
                if request.serial == serial {
                    snapshot = nil
                    regionalSnapshot = nil
                    resetResources()
                    failedScene = request.scene
                    failedRegion = request.region
                } else {
                    // Un lot déjà confirmé peut contenir un append de la
                    // demande annulée. Ne jamais le réappliquer sur cette
                    // base. Les snapshots publiés sont immuables.
                    resetResources()
                }
            }
        }
    }

    private func build(_ request: Request) async throws {
        let scene = request.scene
        guard request.serial == serial, scene.scale.isFinite, scene.scale > 0 else { throw Failure.obsolete }
        let width = ceil(scene.size.width * scene.scale), height = ceil(scene.size.height * scene.scale)
        guard width.isFinite, height.isFinite, width > 0, height > 0, width <= 16384, height <= 16384,
              let grid = RenderTileGrid(width: Int(width), height: Int(height)) else { throw Failure.invalidGeometry }
        let sameGeometry = previousScene?.sameGeometry(as: scene) == true
        if !sameGeometry { resetResources() }
        guard let target = renderer ?? Metal4TileRenderer() else { throw Failure.unavailable }
        guard RenderEnergyEnvironment.shared.refreshMemoryHeadroom(device: target.device) else { throw Failure.budget }
        renderer = target
        var next = sameGeometry ? index : MarkerTileIndex()
        let canAppend = sameGeometry && request.appendedFrom?.revision == previousScene?.revision &&
            request.appendedFrom?.index == next.count && next.count <= request.paints.count
        let first = canAppend ? next.count : 0
        if !canAppend { next = MarkerTileIndex() }
        let bounds = request.paints.dropFirst(first).map(Self.bounds)
        guard let added = next.append(bounds, grid: grid, scale: scene.scale) else { throw Failure.invalidGeometry }

        // Budget prévisionnel avant allocation, y compris les rangées alignées.
        // On ne diminue pas arbitrairement la résolution pour faire tenir la page.
        let alignment = target.device.minimumLinearTextureAlignment(for: .rgba16Float)
        guard alignment > 0, alignment <= 65536 else { throw Failure.budget }
        let row = ((grid.edge * 8 + alignment - 1) / alignment) * alignment
        let maxTileBytes = row * grid.edge
        let allOccupied = Set(next.byTile.keys)
        let occupied = RenderViewportRegion.requestedKeys(allOccupied,region:request.region) { key in
            grid.rect(for:key).map { r in
                CGRect(x:r.minX/scene.scale,y:r.minY/scene.scale,width:r.width/scene.scale,height:r.height/scene.scale)
            }
        }
        guard occupied.count <= coverageLimit / maxTileBytes else { throw Failure.budget }
        let identity = sceneID
        func address(_ tile: RenderTile) -> RenderTileAddress {
            .init(page: scene.page, scene: identity, tile: tile)
        }
        target.setVisible(Set(occupied.map(address)))
        let dirty: Set<RenderTile>
        if canAppend {
            dirty = added
        } else if sameGeometry {
            // Gomme/undo : comparer les couvertures et l'ordre exacts par
            // tuile. Reconstruire seulement les tuiles dont le contenu diffère.
            dirty = Set(occupied.filter { tile in
                let old = index.byTile[tile] ?? [], new = next.byTile[tile] ?? []
                guard old.count == new.count else { return true }
                return zip(old, new).contains { pair in
                    !Self.samePaint(committedPaints[pair.0], request.paints[pair.1])
                }
            })
        } else { dirty = occupied }
        // Attendre la couverture finale hors permis GPU. La grille du
        // facteur a exactement la même échelle physique et des tuiles 256.
        var direct: [Int: [RenderTile: MetalAnnotationResources.Texture]] = [:]
        if grid.edge == LiveStrokeCacheTransfer.liveEdge {
            let needed = Set(dirty.intersection(occupied).flatMap { next.byTile[$0] ?? [] })
            for (i, entry) in request.transfers where needed.contains(i) && request.paints.indices.contains(i) && entry.scale == scene.scale {
                guard let result = await entry.resolve() else { continue }
                try Task.checkCancellation()
                guard request.serial == serial else { throw Failure.obsolete }
                var mapped: [RenderTile: MetalAnnotationResources.Texture] = [:]
                var valid = true
                for (parent, layers) in result {
                    for layer in layers {
                        guard let r = layer.tilePlacement,
                              LiveStrokeCacheTransfer.validPlacement(r,width:layer.texture.width,height:layer.texture.height,
                                  edge:LiveStrokeCacheTransfer.cacheEdge),
                              layer.texture.width == grid.edge, layer.texture.height == grid.edge else { valid = false; break }
                        let key = RenderTile(x:parent.x*2+Int(r.minX)/grid.edge,y:parent.y*2+Int(r.minY)/grid.edge)
                        guard next.byTile[key]?.contains(i) == true, mapped[key] == nil else { valid = false; break }
                        mapped[key] = layer
                    }
                    if !valid { break }
                }
                if valid, !mapped.isEmpty { direct[i] = mapped }
            }
        }
        target.invalidate(Set(dirty.map(address)))
        for key in Array(images.keys) where !occupied.contains(key) || dirty.contains(key) {
            images.removeValue(forKey: key)
        }

        // Nombre de lots borné par la demande ; un défaut de budget ou une
        // éviction qui rend le résultat incomplet déclenche le repli, pas une boucle.
        var remaining = occupied.count + 1
        while target.hasWork {
            guard request.serial == serial, remaining > 0 else { throw Failure.obsolete }
            remaining -= 1
            let visible = Set(occupied.filter { tile in
                guard let r = grid.rect(for: tile) else { return false }
                return CGRect(x:r.minX/scene.scale,y:r.minY/scene.scale,width:r.width/scene.scale,height:r.height/scene.scale).intersects(currentViewport)
            }.map(address))
            let accepted = try await target.renderPending(maxTiles: tileBatch, priority: visible) { key, _, oldVersion in
                guard let pixels = grid.rect(for: key.tile), let members = next.byTile[key.tile] else {
                    throw Failure.invalidGeometry
                }
                let appendMembers = members.filter { $0 >= first }
                let append = canAppend && oldVersion != nil && !appendMembers.isEmpty
                let selected = append ? appendMembers : members
                guard let factor = MarkerSharedSurface(device: target.device, width: Int(pixels.width), height: Int(pixels.height)) else {
                    throw Failure.budget
                }
                if selected.count == 1, let i = selected.first, let coverage = direct[i]?[key.tile],
                   let color = coverage.coverageColor, target.supportsCoverageFactors(),
                   let packet = MetalBufferPool.shared.acquire(device:target.device,bytes:32) {
                    var c = color
                    var flags = SIMD4<UInt32>(scene.dark ? 1 : 0,0,0,0)
                    withUnsafeBytes(of: &c) { if let a = $0.baseAddress { packet.buffer.contents().copyMemory(from:a,byteCount:16) } }
                    withUnsafeBytes(of: &flags) { if let a = $0.baseAddress { packet.buffer.contents().advanced(by:16).copyMemory(from:a,byteCount:16) } }
                    return .vector(baseVersion: append ? oldVersion : nil,packet:packet,output:.init(factor),
                                   dark:scene.dark,coverage:coverage)
                }
                if let packet = Self.vectorPacket(pixels:pixels,scale:scene.scale,dark:scene.dark,
                        paints:request.paints,indices:selected,device:target.device), target.supportsVectorFactors() {
                    // L'append applique le facteur directement à la base
                    // dans le kernel, sans texture de delta intermédiaire.
                    return .vector(baseVersion: append ? oldVersion : nil,packet:packet,output:.init(factor),dark:scene.dark)
                }
                guard Self.rasterize(factor,pixels:pixels,scale:scene.scale,dark:scene.dark,
                                     paints:request.paints,indices:selected) else { throw Failure.unavailable }
                if append, let oldVersion {
                    guard let output = MarkerSharedSurface(device: target.device, width: Int(pixels.width),
                                                           height: Int(pixels.height)) else { throw Failure.budget }
                    return .append(baseVersion: oldVersion, delta: .init(factor), output: .init(output), dark: scene.dark)
                }
                return .replace(.init(factor))
            }
            guard request.serial == serial, !accepted.isEmpty else { throw Failure.obsolete }
            // Publier une région seulement si toutes ses tuiles
            // nécessaires ont été confirmées, jamais une image trouée.
            if target.hasWork, let region = RenderViewportRegion.coverage(viewport:currentViewport,
                    page:scene.size,scale:scene.scale,tileEdge:grid.edge),
               UnifiedPageCompositionPlan.covers(request.region,region:region,page:scene.size),
               regionalSnapshot?.coverage != region || regionalSnapshot?.scene != scene {
                let local = allOccupied.filter { key in
                    guard let r = grid.rect(for:key) else { return false }
                    return CGRect(x:r.minX/scene.scale,y:r.minY/scene.scale,width:r.width/scene.scale,height:r.height/scene.scale).intersects(region)
                }
                let tiles = local.sorted { ($0.y,$0.x) < ($1.y,$1.x) }.compactMap { key -> MetalPlaneTile? in
                    guard let entry = target.texture(for:address(key)), let r = grid.rect(for:key) else { return nil }
                    return MetalPlaneTile(key:key,version:entry.version,resource:entry.resource,
                        rect:CGRect(x:r.minX/scene.scale,y:r.minY/scene.scale,width:r.width/scene.scale,height:r.height/scene.scale))
                }
                if !tiles.isEmpty, tiles.count == local.count {
                    regionalSnapshot = Snapshot(scene:scene,tiles:tiles,paintCount:request.paints.count,coverage:region)
                }
            }
            // Un lot supplémentaire n'est lancé que s'il reste de vraies
            // tuiles à calculer. Donner la priorité aux événements UI.
            await Task.yield()
        }
        guard request.serial == serial else { throw Failure.obsolete }
        var result: [MetalPlaneTile] = []
        result.reserveCapacity(occupied.count)
        for tile in occupied.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            guard let entry = target.texture(for: address(tile)), let pixels = grid.rect(for: tile) else {
                throw Failure.incomplete
            }
            let rect = CGRect(x: pixels.minX / scene.scale, y: pixels.minY / scene.scale,
                              width: pixels.width / scene.scale, height: pixels.height / scene.scale)
            result.append(.init(key: tile, version: entry.version, resource: entry.resource, rect: rect))
        }
        index = next
        committedPaints = request.paints
        previousScene = scene
        if occupied == allOccupied {
            snapshot = Snapshot(scene:scene,tiles:result,paintCount:request.paints.count)
            regionalSnapshot = nil
            plannedRegion = nil
        } else {
            snapshot = nil
            regionalSnapshot = Snapshot(scene:scene,tiles:result,paintCount:request.paints.count,coverage:request.region)
        }
    }

    private static func bounds(_ paint: PageMarkerSource.Paint) -> CGRect {
        switch paint {
        case .vector(let path, _): return path.boundingBoxOfPath
        case .raster(_, let rect): return rect
        }
    }

    private static func samePaint(_ lhs: PageMarkerSource.Paint, _ rhs: PageMarkerSource.Paint) -> Bool {
        switch (lhs, rhs) {
        case (.vector(let a, let ca), .vector(let b, let cb)):
            return (a === b || CFEqual(a, b)) && CFEqual(ca, cb)
        case (.raster(let a, let ra), .raster(let b, let rb)):
            return a === b && ra == rb
        default: return false
        }
    }

    /// Un paquet de contours orientés ; la couverture est calculée
    /// au pixel sur GPU. Les anciens rasters et demandes trop coûteuses
    /// gardent le facteur CoreGraphics de référence.
    private static func vectorPacket(pixels: CGRect, scale: CGFloat, dark: Bool,
                                     paints: [PageMarkerSource.Paint], indices: [Int],
                                     device: any MTLDevice) -> MetalBufferPool.Allocation? {
        guard (1...32).contains(indices.count), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let rect = CGRect(x:pixels.minX/scale,y:pixels.minY/scale,width:pixels.width/scale,height:pixels.height/scale)
        var words = [SIMD4<UInt32>(UInt32(indices.count),dark ? 1 : 0,0,0)]
        var edgeCount = 0
        func bits(_ v: SIMD4<Float>) -> SIMD4<UInt32> {
            SIMD4(v.x.bitPattern,v.y.bitPattern,v.z.bitPattern,v.w.bitPattern)
        }
        for i in indices {
            guard case .vector(let path,let color) = paints[i],
                  let c = color.converted(to:space,intent:.defaultIntent,options:nil)?.components,
                  c.count == 4, c.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                  let edges = PersistentMaskEdges.make(path,rect:rect,scale:scale) else { return nil }
            edgeCount += edges.count
            guard Double(max(1,edgeCount)) * Double(pixels.width*pixels.height) <= 8_000_000 else { return nil }
            words.append(bits(SIMD4(Float(c[0]),Float(c[1]),Float(c[2]),Float(c[3]))))
            words.append(SIMD4(UInt32(edges.count),0,0,0))
            words.append(contentsOf: edges.map(bits))
        }
        guard let packet = MetalBufferPool.shared.acquire(device:device,bytes:words.count*16) else { return nil }
        words.withUnsafeBytes { raw in
            if let address = raw.baseAddress { packet.buffer.contents().copyMemory(from:address,byteCount:raw.count) }
        }
        return packet
    }

    /// Géométrie canonique déjà préparée par PageMarkerSource. La couverture
    /// de chaque geste n'est appliquée qu'une fois, dans son ordre historique.
    private static func rasterize(_ surface: MarkerSharedSurface, pixels: CGRect,
                                  scale: CGFloat, dark: Bool,
                                  paints: [PageMarkerSource.Paint], indices: [Int]) -> Bool {
        // Un espace couleur étendu non représentable ne doit pas être
        // silencieusement écrêté. Repli natif pour la scène entière.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        for i in indices {
            switch paints[i] {
            case .vector(_, let color):
                guard let converted = color.converted(to: space, intent: .defaultIntent, options: nil),
                      let components = converted.components,
                      components.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return false }
            case .raster(let image, _):
                guard image.cgImage != nil, image.imageOrientation == .up else { return false }
            }
        }
        return surface.rasterize { context in
            context.setBlendMode(.copy)
            context.setFillColor(dark ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: surface.width, height: surface.height))
            context.translateBy(x: -pixels.minX, y: CGFloat(surface.height) + pixels.minY)
            context.scaleBy(x: scale, y: -scale)
            context.setBlendMode(dark ? .screen : .multiply)
            context.setShouldAntialias(true)
            for i in indices {
                switch paints[i] {
                case .vector(let path, let color):
                    context.setFillColor(color)
                    context.addPath(path)
                    context.fillPath()
                case .raster(let image, let rect):
                    if let cg = image.cgImage {
                        context.saveGState()
                        context.translateBy(x: rect.minX, y: rect.maxY)
                        context.scaleBy(x: 1, y: -1)
                        context.draw(cg, in: CGRect(origin: .zero, size: rect.size))
                        context.restoreGState()
                    }
                }
            }
        }
    }
}
#endif
