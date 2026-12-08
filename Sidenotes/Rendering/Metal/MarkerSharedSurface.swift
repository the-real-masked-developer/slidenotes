#if !targetEnvironment(simulator)
import Foundation
import CoreGraphics
import Metal
import os

/// Budget global des surfaces réellement détenues, y compris les images que
/// SwiftUI peut encore retenir après éviction. Aucun polling ni timer.
final class MarkerSurfaceBudget: Sendable {
    static let shared = MarkerSurfaceBudget(limit: 64 * 1024 * 1024)
    private let limit: Int
    private let used = OSAllocatedUnfairLock(initialState: 0)

    init(limit: Int) { self.limit = max(0, limit) }
    var bytes: Int { used.withLock { $0 } }

    final class Lease: Sendable {
        private let owner: MarkerSurfaceBudget
        let bytes: Int
        fileprivate init(owner: MarkerSurfaceBudget, bytes: Int) {
            self.owner = owner
            self.bytes = bytes
        }
        deinit { owner.release(bytes) }
    }

    func acquire(_ bytes: Int) -> Lease? {
        guard bytes > 0, bytes <= limit else { return nil }
        let accepted = used.withLock { count in
            guard count <= limit - bytes else { return false }
            count += bytes
            return true
        }
        return accepted ? Lease(owner: self, bytes: bytes) : nil
    }

    private func release(_ bytes: Int) { used.withLock { $0 -= bytes } }
}

/// Une seule allocation partagée par CGContext, Metal et le fournisseur
/// CGImage. Le buffer n'est JAMAIS réécrit après publication. Le fournisseur
/// retient le propriétaire jusqu'à la libération de l'image par le système.
@MainActor
final class MarkerSharedSurface {
    private final class Storage {
        let buffer: any MTLBuffer
        let lease: MarkerSurfaceBudget.Lease
        init(buffer: any MTLBuffer, lease: MarkerSurfaceBudget.Lease) {
            self.buffer = buffer
            self.lease = lease
        }
    }

    let texture: any MTLTexture
    let rowBytes: Int
    let width: Int
    let height: Int
    private let storage: Storage
    private var published = false
    var byteCost: Int { storage.lease.bytes }
    private static let bitmap = CGBitmapInfo.floatComponents
        .union(.byteOrder16Little)
        .union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))

    init?(device: any MTLDevice, width: Int, height: Int,
          budget: MarkerSurfaceBudget = .shared) {
        guard device.hasUnifiedMemory, (1...1024).contains(width), (1...1024).contains(height) else { return nil }
        let alignment = device.minimumLinearTextureAlignment(for: .rgba16Float)
        guard alignment > 0, alignment <= 65536 else { return nil }
        let rowBytes = ((width * 8 + alignment - 1) / alignment) * alignment
        let size = rowBytes * height
        guard let lease = budget.acquire(size),
              let buffer = device.makeBuffer(length: size, options: .storageModeShared) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                   width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: rowBytes) else { return nil }
        self.texture = texture
        self.rowBytes = rowBytes
        self.width = width
        self.height = height
        self.storage = Storage(buffer: buffer, lease: lease)
    }

    /// CGContext ne peut exister pendant une soumission GPU sur cette surface.
    /// Appelé uniquement sur une nouvelle surface avant l'encodage.
    func rasterize(_ paint: (CGContext) -> Void) -> Bool {
        guard !published, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: storage.buffer.contents(), width: width, height: height,
                                      bitsPerComponent: 16, bytesPerRow: rowBytes, space: space,
                                      bitmapInfo: Self.bitmap.rawValue) else { return false }
        paint(context)
        context.flush()
        return true
    }

    /// Après le reçu GPU uniquement. Pas de getBytes, de lecture bloquante
    /// ni de copie explicite du buffer ; CoreGraphics/SwiftUI peuvent en
    /// interne convertir l'image pour l'affichage.
    func image() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let owner = Unmanaged.passRetained(storage)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: storage.buffer.contents(),
                                            size: rowBytes * height, releaseData: { info, _, _ in
            if let info { Unmanaged<Storage>.fromOpaque(info).release() }
        }) else { owner.release(); return nil }
        guard let image = CGImage(width: width, height: height, bitsPerComponent: 16,
                                  bitsPerPixel: 64, bytesPerRow: rowBytes, space: space,
                                  bitmapInfo: Self.bitmap, provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        published = true
        return image
    }
}
#endif
