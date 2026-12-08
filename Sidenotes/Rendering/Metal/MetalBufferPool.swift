#if !targetEnvironment(simulator)
import Foundation
import Metal

/// Pool exact (device, taille, storageModeShared). Le verrou protège
/// exclusivement la liste libre et les compteurs ; jamais d'attente GPU,
/// d'allocation Metal ou de callback sous verrou. Les allocations libres
/// restent comptabilisées dans le budget global.
final class MetalBufferPool: @unchecked Sendable {
    static let shared = MetalBufferPool()
    private struct Entry {
        let buffer: any MTLBuffer
        let lease: MarkerSurfaceBudget.Lease
    }
    private let lock = NSLock()
    private var free: [Entry] = []
    private var idleBytes = 0
    private var idleLimit = 8 * 1024 * 1024
    private var hits = 0
    var reuseCount: Int { lock.withLock { hits } }

    /// Ne jamais exposer une allocation libre. Le dernier propriétaire
    /// (texture/CGDataProvider/commande confirmée) rend seul le buffer.
    final class Allocation {
        let buffer: any MTLBuffer
        private let lease: MarkerSurfaceBudget.Lease
        private let pool: MetalBufferPool?
        fileprivate init(buffer: any MTLBuffer, lease: MarkerSurfaceBudget.Lease, pool: MetalBufferPool?) {
            self.buffer = buffer
            self.lease = lease
            self.pool = pool
        }
        var bytes: Int { lease.bytes }
        deinit { pool?.recycle(buffer: buffer, lease: lease) }
    }

    func acquire(device: any MTLDevice, bytes: Int, budget: MarkerSurfaceBudget = .shared) -> Allocation? {
        guard bytes > 0 else { return nil }
        let pooled = budget === MarkerSurfaceBudget.shared
        if pooled, budget.bytes <= budget.limit,
           let entry = lock.withLock({ () -> Entry? in
               guard let i = free.lastIndex(where: { $0.lease.bytes == bytes && $0.buffer.device === device }) else { return nil }
               let entry = free.remove(at: i)
               idleBytes -= entry.lease.bytes
               hits += 1
               return entry
           }) {
            return Allocation(buffer: entry.buffer, lease: entry.lease, pool: self)
        }
        var lease = budget.acquire(bytes)
        if lease == nil, pooled {
            trim(to: 0)
            lease = budget.acquire(bytes)
        }
        guard let lease, let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }
        return Allocation(buffer: buffer, lease: lease, pool: pooled ? self : nil)
    }

    func setIdleLimit(_ bytes: Int) {
        lock.withLock { idleLimit = max(0, bytes) }
        trim(to: max(0, bytes))
    }

    func trim(to limit: Int = 0) {
        let removed = lock.withLock { () -> [Entry] in
            var evicted: [Entry] = []
            while idleBytes > max(0, limit), !free.isEmpty {
                let victim = free.removeFirst()
                idleBytes -= victim.lease.bytes
                evicted.append(victim)
            }
            return evicted
        }
        withExtendedLifetime(removed) {}
    }

    private func recycle(buffer: any MTLBuffer, lease: MarkerSurfaceBudget.Lease) {
        lock.withLock {
            guard lease.bytes <= idleLimit, idleBytes <= idleLimit - lease.bytes,
                  free.count < 16 else { return }
            free.append(Entry(buffer: buffer, lease: lease))
            idleBytes += lease.bytes
        }
    }
}
#endif
