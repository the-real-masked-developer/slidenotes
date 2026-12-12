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
        var ranks: [RenderTile:Int] = [:]
        for (i,key) in priority.enumerated() where ranks[key] == nil { ranks[key] = i }
        work.sort { (ranks[$0.tile] ?? Int.max) < (ranks[$1.tile] ?? Int.max) }
        if work.isEmpty {
            scene = requestedScene
            identities = next
            textures = proposed
            return Snapshot(scene: requestedScene, textures: proposed)
        }

        busy = true
        defer { busy = false }
        let token = generation
        // Le lot borné ne monopolisera pas le GPU pendant un carnet dense.
        // La publication reste atomique pour la révision entière.
        for start in stride(from: 0, to: work.count, by: 4) {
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
                guard let output = makeTexture() else { throw Failure.budget }
                let inputs: [MetalAnnotationResources.Texture]
                if case .append(let first) = change.action,
                   let base = textures[change.tile] {
                    inputs = [base] + (try load(change.tile, first))
                    appendedTiles += 1
                } else {
                    inputs = try load(change.tile, 0)
                }
                guard inputs.allSatisfy({ resource in
                    let t = resource.texture
                    return t.device === compositor.device && t.textureType == .type2D &&
                        resource.isInkLayer && LiveStrokeCacheTransfer.validPlacement(resource.tilePlacement ?? CGRect(x: 0,y: 0,width: edge,height: edge),
                            width: t.width,height: t.height,edge: edge) &&
                        t.sampleCount == 1 && t.usage.contains(.shaderRead)
                }) else { throw Failure.invalidGeometry }
                passes.append(.init(output: output, inputs: inputs))
                proposed[change.tile] = output
            }
            try await compositor.composeInkTiles(passes, admitted: permit, stillCurrent: { self.generation == token })
            try Task.checkCancellation()
            guard token == generation else { throw Failure.obsolete }
            submissions += 1
            composedTiles += passes.count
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
