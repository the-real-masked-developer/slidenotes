#if !targetEnvironment(simulator)
import Foundation
import Metal

/// Propriétaire de textures dérivées, jamais des données du carnet.
/// Un seul lot GPU en vol ; toutes les allocations du lot sont comptées
/// avant soumission, le cache ne peut dépasser son budget.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class Metal4TileRenderer {
    @MainActor struct Resource {
        let texture: any MTLTexture
        let surface: MarkerSharedSurface?
        init(_ texture: any MTLTexture) { self.texture = texture; surface = nil }
        init(_ surface: MarkerSharedSurface) { self.texture = surface.texture; self.surface = surface }
        var cost: Int { surface?.byteCost ?? texture.allocatedSize }
    }
    @MainActor struct Entry {
        let version: UInt64
        let resource: Resource
        var texture: any MTLTexture { resource.texture }
    }

    enum Update {
        /// Facteur complet reconstruit à partir de la source canonique.
        case replace(Resource)
        /// Facteur du seul nouveau geste, base exacte exigée.
        case append(baseVersion: UInt64, delta: Resource, output: Resource? = nil, dark: Bool = false)
        case vector(baseVersion: UInt64?, packet: MetalBufferPool.Allocation, output: Resource, dark: Bool,
                    coverage: MetalAnnotationResources.Texture? = nil)
    }

    enum Failure: Error { case missingBase, invalidTexture, budget, inactive }

    @MainActor private struct Cached {
        let entry: Entry
        var touched: UInt64
        var cost: Int { entry.resource.cost }
    }

    private let backend: Metal4FactorBackend
    private var demand = RenderDemand()
    private var entries: [RenderTileAddress: Cached] = [:]
    private var clock: UInt64 = 0
    private(set) var cacheBytes = 0
    private(set) var byteLimit: Int
    private(set) var submissions = 0
    var hasWork: Bool { demand.hasWork }
    var isBusy: Bool { demand.isBusy }
    var device: any MTLDevice { backend.device }
    func supportsVectorFactors() -> Bool { backend.prepareVectorPipelines() }
    func supportsCoverageFactors() -> Bool { backend.prepareCoveragePipelines() }

    init?(byteLimit: Int = 32 * 1024 * 1024) {
        guard byteLimit > 0, let backend = Metal4FactorBackend.shared else { return nil }
        self.backend = backend
        self.byteLimit = byteLimit
    }

    func setVisible(_ keys: Set<RenderTileAddress>) {
        demand.setVisible(keys)
        for key in Array(entries.keys) where !keys.contains(key) { remove(key) }
    }

    func invalidate(_ keys: Set<RenderTileAddress>) { demand.invalidate(keys) }

    func setActive(_ active: Bool) {
        demand.setActive(active)
        if !active { releaseCache() }
    }

    /// Appeler sur avertissement mémoire ; les textures en vol restent
    /// détenues par la commande jusqu'à sa fin. Pas de relance automatique.
    func releaseCache() {
        demand.invalidate(Set(entries.keys).union(demand.visible))
        entries.removeAll()
        cacheBytes = 0
    }

    func setByteLimit(_ limit: Int) {
        byteLimit = max(1, limit)
        _ = reserve(0, preserving: [])
    }

    func texture(for key: RenderTileAddress) -> Entry? {
        guard demand.active, demand.visible.contains(key), !demand.isDirty(key),
              let cached = entries[key] else { return nil }
        clock &+= 1
        entries[key]?.touched = clock
        return cached.entry
    }

    /// Le fournisseur reçoit les versions exactes demandées. Après une
    /// éviction, il doit reconstruire le facteur canonique (pas de delta
    /// sans base). Les entrées ne sont jamais modifiées en place.
    /// Retourne les tuiles publiées ; aucune boucle de retry ou minuterie.
    @discardableResult
    func renderPending(maxTiles: Int = 4, priority: Set<RenderTileAddress> = [],
                       makeUpdate: (RenderTileAddress, UInt64, UInt64?) throws -> Update) async throws -> Set<RenderTileAddress> {
        guard demand.active, demand.hasWork else { return [] }
        // Admission avant les rasterisations/allocation, pas uniquement
        // avant l'encodage. Une demande annulée n'aura préparé aucune tuile.
        let permit = try await RenderEnergyScheduler.shared.acquire(.maintenance)
        defer { RenderEnergyScheduler.shared.release(permit) }
        try Task.checkCancellation()
        guard demand.active else { throw Failure.inactive }
        guard let batch = demand.begin(maxTiles: min(maxTiles, 8), priority: priority) else { return [] }
        var proposed: [RenderTileAddress: Entry] = [:]
        var operations: [Metal4FactorBackend.Operation] = []
        var vectors: [Metal4FactorBackend.VectorOperation] = []
        var retained: [Resource] = []
        defer { withExtendedLifetime(retained) {} }
        var staging = 0
        let protected = Set(batch.versions.keys)
        var succeeded: Set<RenderTileAddress> = []
        defer { _ = demand.complete(batch, succeeded: []) }
        for (key, version) in batch.versions {
            let old = entries[key]?.entry
            let update = try makeUpdate(key, version, old?.version)
            let resource: Resource
            switch update {
            case .replace(let factor):
                guard backend.isCompatible(factor.texture), factor.texture.usage.contains(.shaderRead) else {
                    throw Failure.invalidTexture
                }
                resource = factor
                guard addCost(factor.cost, to: &staging), reserve(staging, preserving: protected) else {
                    throw Failure.budget
                }
            case .append(let baseVersion, let delta, let providedOutput, let dark):
                guard let old, old.version == baseVersion else { throw Failure.missingBase }
                guard backend.isCompatible(delta.texture), delta.texture.width == old.texture.width,
                      delta.texture.height == old.texture.height else { throw Failure.invalidTexture }
                if let providedOutput { resource = providedOutput }
                else if let output = backend.makeTexture(width: delta.texture.width, height: delta.texture.height) {
                    resource = Resource(output)
                } else { throw Failure.invalidTexture }
                guard addCost(delta.cost, to: &staging),
                      addCost(resource.cost, to: &staging),
                      reserve(staging, preserving: protected) else { throw Failure.budget }
                operations.append(.init(base: old.texture, delta: delta.texture, output: resource.texture, dark: dark))
                retained.append(delta)
                retained.append(old.resource)
            case .vector(let baseVersion, let packet, let output, let dark, let coverage):
                var base: (any MTLTexture)?
                if let baseVersion {
                    guard let old, old.version == baseVersion else { throw Failure.missingBase }
                    base = old.texture
                    retained.append(old.resource)
                }
                resource = output
                guard backend.isCompatible(output.texture),
                      addCost(packet.bytes, to: &staging), addCost(output.cost, to: &staging),
                      reserve(staging, preserving: protected) else { throw Failure.budget }
                vectors.append(.init(base:base,output:output.texture,packet:packet,dark:dark,coverage:coverage))
            }
            proposed[key] = Entry(version: version, resource: resource)
            succeeded.insert(key)
        }
        if !operations.isEmpty || !vectors.isEmpty {
            submissions += 1
            try await backend.compose(operations, vectors: vectors, admitted: permit)
        }
        // Après l'await, foreground, visibilité, budget et versions peuvent
        // avoir changé. Ne jamais publier un résultat obsolète.
        guard demand.active, reserve(staging, preserving: protected) else { throw Failure.budget }
        let accepted = demand.complete(batch, succeeded: succeeded)
        for key in accepted {
            guard let entry = proposed[key] else { continue }
            remove(key)
            clock &+= 1
            entries[key] = Cached(entry: entry, touched: clock)
            cacheBytes += entry.resource.cost
        }
        return accepted
    }

    private func addCost(_ cost: Int, to value: inout Int) -> Bool {
        guard cost >= 0, cost <= byteLimit, value <= byteLimit - cost else { return false }
        value += cost
        return true
    }

    private func reserve(_ extra: Int, preserving keys: Set<RenderTileAddress>) -> Bool {
        guard extra >= 0, extra <= byteLimit else { return false }
        while cacheBytes > byteLimit - extra {
            guard let victim = entries.filter({ !keys.contains($0.key) })
                .min(by: { $0.value.touched < $1.value.touched })?.key else { return false }
            remove(victim)
            demand.invalidate([victim])
        }
        return true
    }

    private func remove(_ key: RenderTileAddress) {
        if let old = entries.removeValue(forKey: key) { cacheBytes -= old.cost }
    }
}
#endif
