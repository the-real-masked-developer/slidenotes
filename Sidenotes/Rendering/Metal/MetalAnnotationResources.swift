#if !targetEnvironment(simulator)
import UIKit
import SwiftUI
import Metal
import CoreGraphics

/// Propriétaire global des textures d'annotations. Les surfaces de facteurs
/// existantes et les nouvelles textures utilisent les mêmes leases de budget.
/// Les clés faibles ne prolongent pas la vie d'une page ou d'un raster.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalAnnotationResources {
    static let shared = MetalAnnotationResources()
    private final class Cached {
        weak var image: UIImage?
        weak var resource: Texture?
        init(image: UIImage, resource: Texture) { self.image = image; self.resource = resource }
    }

    final class Texture {
        let texture: any MTLTexture
        /// Identité de contenu immuable, distincte de l'adresse réutilisable
        /// d'une texture libérée. Ne jamais modifier les pixels publiés.
        let cacheIdentity = UUID()
        /// Couleur non prémultipliée d'une couverture R8, nil pour BGRA8.
        /// Une autre couleur impose une autre identité de couche.
        let coverageColor: SIMD4<Float>?
        private let owner: AnyObject
        let persistentMask: MetalBufferPool.Allocation?
        let tilePlacement: CGRect?
        init(texture: any MTLTexture, owner: AnyObject, coverageColor: SIMD4<Float>? = nil,
             persistentMask: MetalBufferPool.Allocation? = nil, tilePlacement: CGRect? = nil) {
            self.texture = texture
            self.owner = owner
            self.coverageColor = coverageColor
            self.persistentMask = persistentMask
            self.tilePlacement = tilePlacement
        }

        var isInkLayer: Bool {
            switch texture.pixelFormat {
            case .bgra8Unorm: return coverageColor == nil
            case .r8Unorm:
                guard let c = coverageColor else { return false }
                return [c.x, c.y, c.z, c.w].allSatisfy { $0.isFinite && (0...1).contains($0) }
            default: return false
            }
        }
    }

    private var rasters: [ObjectIdentifier: Cached] = [:]
    private let drawableBudget = MarkerSurfaceBudget.drawables

    struct DrawableLease: Sendable {
        let bytes: MarkerSurfaceBudget.Lease
        let count: MarkerSurfaceBudget.Lease
    }

    func reserveDrawables(width: Int, height: Int) -> DrawableLease? {
        guard (1...4096).contains(width), (1...4096).contains(height),
              width * height <= 8_000_000 else { return nil }
        // Estimation conservatrice avec alignement des rangées et deux drawables.
        let rowBytes = ((width * 4 + 255) / 256) * 256
        guard let count = MarkerSurfaceBudget.drawableCount.acquire(1),
              let bytes = drawableBudget.acquire(rowBytes * height * 2) else { return nil }
        return DrawableLease(bytes: bytes, count: count)
    }

    func factor(_ tile: MetalPlaneTile) -> Texture? {
        guard let surface = tile.resource.surface else { return nil }
        return Texture(texture: tile.resource.texture, owner: surface)
    }

    /// Encre canonique PencilKit : import d'un raster déjà préparé, sans
    /// retessellation approximative des largeurs, pression ou masques.
    func ink(_ image: UIImage, device: any MTLDevice) -> Texture? {
        let key = ObjectIdentifier(image)
        if let item = rasters[key], item.image === image, let resource = item.resource,
           resource.texture.device === device { return resource }
        guard image.imageOrientation == .up, let cg = image.cgImage,
              let resource = raster(width: cg.width, height: cg.height, device: device, paint: { context in
                  context.setBlendMode(.copy)
                  context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
              }) else { return nil }
        rasters = rasters.filter { $0.value.image != nil && $0.value.resource != nil }
        rasters[key] = Cached(image: image, resource: resource)
        return resource
    }

    /// Le masque visible est appliqué au trait seul dans sa passe source-over.
    /// Les autres traits, même superposés, ne subissent jamais sa découpe.
    func persistentlyMasked(_ source: Texture, path: CGPath, rect: CGRect,
                            scale: CGFloat, device: any MTLDevice) -> Texture? {
        guard source.texture.pixelFormat == .bgra8Unorm, source.persistentMask == nil,
              let edges = PersistentMaskEdges.make(path, rect: rect, scale: scale),
              let allocation = MetalBufferPool.shared.acquire(device: device, bytes: 16 + edges.count * 16) else { return nil }
        var header = SIMD4<UInt32>(UInt32(edges.count), 0, 0, 0)
        withUnsafeBytes(of: &header) { raw in
            if let address = raw.baseAddress { allocation.buffer.contents().copyMemory(from: address, byteCount: raw.count) }
        }
        edges.withUnsafeBytes { raw in
            if let address = raw.baseAddress, !raw.isEmpty {
                allocation.buffer.contents().advanced(by: 16).copyMemory(from: address, byteCount: raw.count)
            }
        }
        return Texture(texture: source.texture, owner: source, persistentMask: allocation)
    }

    /// Couverture analytique de la gomme, évaluée directement dans la
    /// passe destination-out. Le tampon contient seulement les arêtes.
    func erasureGeometry(_ path: CGPath, page: CGRect, scale: CGFloat,
                         device: any MTLDevice) -> (MetalBufferPool.Allocation, CGRect)? {
        guard scale.isFinite, scale > 0 else { return nil }
        let region = path.boundingBoxOfPath.insetBy(dx: -2 / scale, dy: -2 / scale).intersection(page)
        guard !region.isNull, !region.isEmpty else { return nil }
        let x = floor(region.minX * scale), y = floor(region.minY * scale)
        let w = ceil(region.maxX * scale) - x, h = ceil(region.maxY * scale) - y
        guard [x,y,w,h].allSatisfy({ $0.isFinite }), w >= 1, h >= 1,
              w <= 4096, h <= 4096 else { return nil }
        let rect = CGRect(x: x / scale, y: y / scale, width: w / scale, height: h / scale)
        guard let edges = PersistentMaskEdges.make(path, rect: rect, scale: scale),
              // Éviter les demandes dont le fragment coûterait davantage
              // que le raster de référence. Aucun échantillonnage tronqué.
              Double(w * h) * Double(max(1, edges.count)) <= 16_000_000,
              let allocation = MetalBufferPool.shared.acquire(device: device, bytes: 16 + edges.count * 16) else { return nil }
        var header = SIMD4<UInt32>(UInt32(edges.count), UInt32(w), UInt32(h), 0)
        withUnsafeBytes(of: &header) { raw in
            if let address = raw.baseAddress { allocation.buffer.contents().copyMemory(from: address, byteCount: raw.count) }
        }
        edges.withUnsafeBytes { raw in
            if let address = raw.baseAddress, !raw.isEmpty {
                allocation.buffer.contents().advanced(by: 16).copyMemory(from: address, byteCount: raw.count)
            }
        }
        return (allocation, rect)
    }

    /// Couverture du masque d'effacement : raster limité à son empreinte,
    /// destination-out exécuté par Metal dans la même passe que les annotations.
    func mask(_ path: CGPath, page: CGRect, scale: CGFloat, device: any MTLDevice) -> (Texture, CGRect)? {
        let rect = path.boundingBoxOfPath.insetBy(dx: -2 / scale, dy: -2 / scale).intersection(page)
        guard !rect.isNull, !rect.isEmpty else { return nil }
        let x = floor(rect.minX * scale), y = floor(rect.minY * scale)
        let w = ceil(rect.maxX * scale) - x, h = ceil(rect.maxY * scale) - y
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0,
              w <= 4096, h <= 4096,
              let result = coverageRaster(width: Int(w), height: Int(h), device: device, paint: { context in
                  context.translateBy(x: -x, y: h + y)
                  context.scaleBy(x: scale, y: -scale)
                  context.setFillColor(CGColor(gray: 1, alpha: 1))
                  context.setShouldAntialias(true)
                  context.addPath(path)
                  context.fillPath()
              }) else { return nil }
        return (result, CGRect(x: x / scale, y: y / scale, width: w / scale, height: h / scale))
    }

    /// Un seul canal de couverture, pas quatre octets BGRA par pixel.
    /// La géométrie CGPath canonique reste la référence ; le shader
    /// applique cette couverture R8 en destination-out sans readback.
    private func coverageRaster(width: Int, height: Int, device: any MTLDevice,
                                paint: (CGContext) -> Void) -> Texture? {
        guard device.hasUnifiedMemory, (1...4096).contains(width), (1...4096).contains(height),
              width * height <= 12_000_000 else { return nil }
        let alignment = device.minimumLinearTextureAlignment(for: .r8Unorm)
        guard alignment > 0, alignment <= 65536 else { return nil }
        let row = ((width + alignment - 1) / alignment) * alignment
        guard let allocation = MetalBufferPool.shared.acquire(device: device, bytes: row * height),
              let context = CGContext(data: allocation.buffer.contents(), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: row,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setBlendMode(.normal)
        paint(context)
        context.flush()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm,
                                                                   width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = allocation.buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: row) else { return nil }
        return Texture(texture: texture, owner: allocation)
    }

    /// Dessiner la région SwiftUI/PDF directement dans le buffer
    /// partagé qui sert de texture BGRA8. Pas de UIImage intermédiaire,
    /// de capture d'écran, de readback GPU ni de bitmap pleine page.
    func staticPlane<V: View>(_ view: V, size: CGSize, scale: CGFloat,
                              opaque: Bool, device: any MTLDevice) -> Texture? {
        let w = (size.width * scale).rounded(), h = (size.height * scale).rounded()
        guard scale.isFinite, scale > 0, w.isFinite, h.isFinite,
              w >= 1, h >= 1, w <= 4096, h <= 4096, w*h <= 8_000_000,
              abs(w-size.width*scale) < 0.0001, abs(h-size.height*scale) < 0.0001 else { return nil }
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = scale
        renderer.colorMode = .nonLinear
        renderer.isOpaque = opaque
        var drawn = false
        let result = raster(width: Int(w), height: Int(h), device: device) { context in
            context.saveGState()
            defer { context.restoreGState() }
            if opaque {
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            }
            context.scaleBy(x: scale, y: scale)
            renderer.render(rasterizationScale: scale) { actualSize, draw in
                guard abs(actualSize.width-size.width) < 0.001,
                      abs(actualSize.height-size.height) < 0.001 else { return }
                draw(context)
                drawn = true
            }
        }
        return drawn ? result : nil
    }

    private func raster(width: Int, height: Int, device: any MTLDevice,
                        paint: (CGContext) -> Void) -> Texture? {
        guard device.hasUnifiedMemory, (1...4096).contains(width), (1...4096).contains(height),
              width * height <= 12_000_000 else { return nil }
        let alignment = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
        guard alignment > 0, alignment <= 65536 else { return nil }
        let row = ((width * 4 + alignment - 1) / alignment) * alignment
        let bytes = row * height
        guard let allocation = MetalBufferPool.shared.acquire(device: device, bytes: bytes) else { return nil }
        let buffer = allocation.buffer
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.contents(), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: row, space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                          CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        paint(context)
        context.flush()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                   width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: row) else { return nil }
        return Texture(texture: texture, owner: allocation)
    }
}
#endif
