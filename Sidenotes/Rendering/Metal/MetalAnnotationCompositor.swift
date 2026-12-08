#if !targetEnvironment(simulator)
import Foundation
import CoreGraphics
import Metal
import QuartzCore

/// Un compositor pour les deux plans d'annotations. Le contenu SwiftUI et
/// les objets de premier plan restent entre les plans, dans leur ordre
/// historique. Aucune capture d'écran ni lecture GPU vers CPU.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalAnnotationCompositor {
    enum Failure: Error { case unavailable, obsolete, encoding, gpu }
    struct Item {
        let resource: MetalAnnotationResources.Texture
        let rect: CGRect
        var erases: Bool = false
    }

    static let shared: MetalAnnotationCompositor? = MetalAnnotationCompositor()
    let device: any MTLDevice
    private let queue: any MTL4CommandQueue
    private let command: any MTL4CommandBuffer
    private let allocator: any MTL4CommandAllocator
    private let arguments: any MTL4ArgumentTable
    private let over: any MTLRenderPipelineState
    private let erase: any MTLRenderPipelineState

    private init?() {
        guard let device = Metal4FactorBackend.shared?.device,
              let queue = device.makeMTL4CommandQueue(),
              let command = device.makeCommandBuffer(),
              let allocator = device.makeCommandAllocator(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "sidenotes_plane_vertex"),
              let fragment = library.makeFunction(name: "sidenotes_plane_fragment") else { return nil }
        func pipeline(erasing: Bool) -> (any MTLRenderPipelineState)? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = erasing ? .zero : .one
            attachment.sourceAlphaBlendFactor = erasing ? .zero : .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        let table = MTL4ArgumentTableDescriptor()
        table.maxTextureBindCount = 1
        guard let arguments = try? device.makeArgumentTable(descriptor: table),
              let over = pipeline(erasing: false), let erase = pipeline(erasing: true) else { return nil }
        self.device = device
        self.queue = queue
        self.command = command
        self.allocator = allocator
        self.arguments = arguments
        self.over = over
        self.erase = erase
    }

    /// Le caller détient l'admission drawable jusqu'au reçu. L'attente
    /// Core Animation se fait hors du permis GPU global ; le compute peut
    /// continuer. Réacquérir le permis avant tout accès au command buffer.
    func present(layer: CAMetalLayer, size: CGSize, clear: MTLClearColor,
                 items: [Item], stillCurrent: () -> Bool,
                 presented: @escaping @Sendable () -> Void) async throws {
        guard stillCurrent(), size.width > 0, size.height > 0 else { throw Failure.obsolete }
        try Task.checkCancellation()
        let acquisition = MetalDrawableAcquisition(layer: layer)
        guard let receipt = await acquisition.acquire() else { throw Failure.unavailable }
        try Task.checkCancellation()
        guard stillCurrent() else { throw Failure.obsolete }
        let scheduler = RenderEnergyScheduler.shared
        let admitted = try await scheduler.acquire(.maintenance)
        defer { scheduler.release(admitted) }
        try Task.checkCancellation()
        guard stillCurrent(), scheduler.maySubmit(admitted) else { throw Failure.obsolete }
        let drawable = receipt.drawable
        let residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        residency.addAllocation(drawable.texture)
        for item in items {
            residency.addAllocation(item.resource.texture)
            if let buffer = item.resource.texture.buffer { residency.addAllocation(buffer) }
        }
        residency.commit()
        defer { allocator.reset() }
        command.beginCommandBuffer(allocator: allocator)
        command.useResidencySet(residency)
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clear
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass, options: []) else {
            command.endCommandBuffer()
            throw Failure.encoding
        }
        let sx = CGFloat(drawable.texture.width) / size.width
        let sy = CGFloat(drawable.texture.height) / size.height
        for item in items {
            let rect = item.rect
            guard !rect.isEmpty, rect.minX.isFinite, rect.minY.isFinite,
                  rect.maxX.isFinite, rect.maxY.isFinite else { continue }
            encoder.setRenderPipelineState(item.erases ? erase : over)
            encoder.setViewport(MTLViewport(originX: Double(rect.minX * sx), originY: Double(rect.minY * sy),
                                            width: Double(rect.width * sx), height: Double(rect.height * sy),
                                            znear: 0, zfar: 1))
            arguments.setTexture(item.resource.texture.gpuResourceID, index: 0)
            encoder.setArgumentTable(arguments, stages: .fragment)
            encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }
        encoder.endEncoding()
        command.endCommandBuffer()
        drawable.addPresentedHandler { _ in presented() }
        queue.waitForDrawable(drawable)
        let ok: Bool = await withCheckedContinuation { continuation in
            let options = MTL4CommitOptions()
            options.addFeedbackHandler { feedback in continuation.resume(returning: feedback.error == nil) }
            queue.commit([command], options: options)
            queue.signalDrawable(drawable)
            drawable.present()
        }
        withExtendedLifetime((items, drawable, residency)) {}
        guard ok else { throw Failure.gpu }
    }
}
#endif
