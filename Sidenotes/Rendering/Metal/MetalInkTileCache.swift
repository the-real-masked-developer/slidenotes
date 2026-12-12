#if !targetEnvironment(simulator)
import Foundation
import Metal
import CoreGraphics

/// Cache dérivé du plan d'encre opaque, indépendant des facteurs de marqueur.
/// Sources immuables de la taille de la tuile : BGRA8 prémultiplié exact
/// ou couverture R8 et couleur issue d'un geste GPU stabilisé. Le fournisseur
/// possède la responsabilité de la parité par trait. Rien n'est persisté.
/// L'éditeur peut fournir les couches sales à la demande ; les textures
/// sources ne sont pas conservées au-delà de leur lot GPU.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalInkTileCache {
    enum Failure: Error { case unavailable, invalidGeometry, budget, busy, obsolete }
    struct Request {
        let scene: UUID
        /// Seulement les tuiles demandées, non vides. Les indices signés
        /// conservent le repère InkRegionIndex, même hors origine de page.
        let layers: [RenderTile: [MetalAnnotationResources.Texture]]

        var identities: [RenderTile: [UUID]] {
            layers.mapValues { $0.map(\.cacheIdentity) }
        }
    }

    struct Snapshot {
        let scene: UUID
        let textures: [RenderTile: MetalAnnotationResources.Texture]
    }

    private let compositor: MetalAnnotationCompositor
    private let budget: MarkerSurfaceBudget
    private let storageMode: MTLStorageMode
    let edge: Int
    private var scene: UUID?
    private var identities: [RenderTile: [UUID]] = [:]
    private var textures: [RenderTile: MetalAnnotationResources.Texture] = [:]
    private var generation = UUID()
    private var busy = false
    private(set) var composedTiles = 0
    private(set) var reusedTiles = 0
    private(set) var appendedTiles = 0
    private(set) var submissions = 0
    private(set) var adoptedTiles = 0

    /// .shared réservé aux tests physiques de pixels. En production les
    /// textures de résultat sont privées et ne sont jamais lues par CPU.
    init?(edge: Int = InkRegionIndex.tilePixels,
          budget: MarkerSurfaceBudget = .shared,
          storageMode: MTLStorageMode = .private) {
        guard (64...1024).contains(edge), let compositor = MetalAnnotationCompositor.shared else { return nil }
        self.edge = edge
        self.compositor = compositor
        self.budget = budget
        self.storageMode = storageMode
    }

    /// Ne jamais révéler une ancienne révision, même si sa texture survit
    /// à une erreur, une mutation de géométrie ou une commande en vol.
    func snapshot(matching request: Request) -> Snapshot? {
        guard scene == request.scene, identities == request.identities else { return nil }
        return Snapshot(scene: request.scene, textures: textures)
    }

    func reset() {
        generation = UUID()
        scene = nil
        identities.removeAll()
        textures.removeAll()
    }

    /// Retire les tuiles hors demande immédiatement. Un consommateur qui
    /// détient un ancien snapshot garde ses leases jusqu'à leur libération.
    func retainOnly(_ visible: Set<RenderTile>) {
        generation = UUID()
        textures = textures.filter { visible.contains($0.key) }
        identities = identities.filter { visible.contains($0.key) }
    }

    @discardableResult
    func update(_ request: Request) async throws -> Snapshot {
        try await update(scene: request.scene, identities: request.identities) { tile, first in
            guard let layers = request.layers[tile], first < layers.count else { throw Failure.invalidGeometry }
            return Array(layers.dropFirst(first))
        }
    }

    /// Les identités décrivent le contenu canonique, pas les allocations
    /// temporaires. Charger uniquement le suffixe ou le lot de reconstruction,
    /// sous le permis GPU. Les anciens résultats gardent leur lease.
    @discardableResult
    func update(scene requestedScene: UUID, identities next: [RenderTile: [UUID]],
                priority: [RenderTile] = [],
                priorityProvider: (@MainActor () -> [RenderTile])? = nil,
                progress: (@MainActor (Snapshot) -> Void)? = nil,
                adoptCompleteRaster: Bool = false,
                load: @MainActor (RenderTile, Int) throws -> [MetalAnnotationResources.Texture]) async throws -> Snapshot {
        guard !busy else { throw Failure.busy }
        guard let delta = InkTileCachePlan.diff(previous: identities, next: next,
                                               sameScene: scene == requestedScene) else { throw Failure.invalidGeometry }

        // Les tuiles inchangées gardent exactement leur texture, pas une
        // nouvelle copie. Les anciens résultats sont immuables.
        var proposed: [RenderTile: MetalAnnotationResources.Texture] = [:]
        var work: [InkTileCachePlan.Change] = []
        for change in delta.changes {
            if change.action == .keep, let texture = textures[change.tile] {
                proposed[change.tile] = texture
                reusedTiles += 1
            } else { work.append(change) }
        }
        var currentPriority = priority
        func ranks(_ order: [RenderTile]) -> [RenderTile:Int] {
            var result: [RenderTile:Int] = [:]
            for (i,key) in order.enumerated() where result[key] == nil { result[key] = i }
            return result
        }
        var rank = ranks(currentPriority)
        work.sort { (rank[$0.tile] ?? Int.max) < (rank[$1.tile] ?? Int.max) }
        if work.isEmpty {
            scene = requestedScene
            identities = next
            textures = proposed
            return Snapshot(scene: requestedScene, textures: proposed)
        }

        busy = true
        defer { busy = false }
        let token = generation
        // Le lot borné ne monopolise pas le GPU. Les régions exactes
        // peuvent être publiées avant le snapshot intégral.
        for start in stride(from: 0, to: work.count, by: 4) {
            if let nextPriority = priorityProvider?(), nextPriority != currentPriority {
                currentPriority = nextPriority
                rank = ranks(nextPriority)
                let ordered = work[start...].sorted { (rank[$0.tile] ?? Int.max) < (rank[$1.tile] ?? Int.max) }
                work.replaceSubrange(start...,with:ordered)
            }
            try Task.checkCancellation()
            guard token == generation else { throw Failure.obsolete }
            // Admission avant les allocations et la préparation, comme
            // pour le cache de facteurs. Le compositor emprunte ce permis.
            let scheduler = RenderEnergyScheduler.shared
            let permit = try await scheduler.acquire(.maintenance)
            defer { scheduler.release(permit) }
            try Task.checkCancellation()
            guard token == generation, scheduler.maySubmit(permit) else { throw Failure.obsolete }
            var passes: [MetalAnnotationCompositor.InkTilePass] = []
            let batch = work[start..<min(start + 4, work.count)]
            for change in batch {
                let inputs: [MetalAnnotationResources.Texture]
                let appending: Bool
                if case .append(let first) = change.action,
                   let base = textures[change.tile] {
                    appending = true
                    inputs = [base] + (try load(change.tile, first))
                    appendedTiles += 1
                } else {
                    appending = false
                    inputs = try load(change.tile, 0)
                }
                guard inputs.allSatisfy({ resource in
                    let t = resource.texture
                    return t.device === compositor.device && t.textureType == .type2D &&
                        resource.isInkLayer && LiveStrokeCacheTransfer.validPlacement(resource.tilePlacement ?? CGRect(x: 0,y: 0,width: edge,height: edge),
                            width: t.width,height: t.height,edge: edge) &&
                        t.sampleCount == 1 && t.usage.contains(.shaderRead)
                }) else { throw Failure.invalidGeometry }
                // Un raster complet, déjà prémultiplié et sans masque
                // additionnel, est le résultat exact du source-over sur
                // transparent. Éviter la texture de destination et le draw.
                if adoptCompleteRaster, !appending, inputs.count == 1, let source = inputs.first,
                   source.texture.pixelFormat == .bgra8Unorm, source.coverageColor == nil,
                   source.persistentMask == nil, source.texture.width == edge, source.texture.height == edge,
                   source.tilePlacement == nil || source.tilePlacement == CGRect(x:0,y:0,width:edge,height:edge) {
                    proposed[change.tile] = source
                    adoptedTiles += 1
                    continue
                }
                guard let output = makeTexture() else { throw Failure.budget }
                passes.append(.init(output: output, inputs: inputs))
                proposed[change.tile] = output
            }
            if !passes.isEmpty {
                try await compositor.composeInkTiles(passes, admitted: permit, stillCurrent: { self.generation == token })
                submissions += 1
                composedTiles += passes.count
            }
            try Task.checkCancellation()
            guard token == generation else { throw Failure.obsolete }
            if start+batch.count < work.count {
                progress?(Snapshot(scene:requestedScene,textures:proposed))
            }
        }
        guard proposed.count == next.count, token == generation else { throw Failure.obsolete }
        scene = requestedScene
        identities = next
        textures = proposed
        return Snapshot(scene: requestedScene, textures: proposed)
    }

    private func makeTexture() -> MetalAnnotationResources.Texture? {
        guard budget.canAcquire(edge * edge * 4) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                  width: edge, height: edge, mipmapped: false)
        descriptor.storageMode = storageMode
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = compositor.device.makeTexture(descriptor: descriptor),
              let lease = budget.acquire(max(edge * edge * 4, texture.allocatedSize)) else { return nil }
        return MetalAnnotationResources.Texture(texture: texture, owner: lease)
    }
}
#endif
