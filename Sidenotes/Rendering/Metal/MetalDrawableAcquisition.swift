#if !targetEnvironment(simulator)
import QuartzCore
import Metal
import Foundation

/// Apple permet l'acquisition d'un drawable sur une file de rendu.
/// Ce pont ne transporte aucune UIView, ne modifie aucune propriété
/// du calque et ne conserve pas le drawable après la remise du reçu.
@available(iOS 26.0, macCatalyst 26.0, *)
final class MetalDrawableAcquisition: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "sidenotes.metal.drawable", qos: .userInitiated)
    private let layer: CAMetalLayer
    @MainActor init(layer: CAMetalLayer) { self.layer = layer }

    struct Receipt: @unchecked Sendable {
        let drawable: any CAMetalDrawable
    }

    nonisolated func acquire() async -> Receipt? {
        await withCheckedContinuation { continuation in
            Self.queue.async { [self] in
                autoreleasepool {
                    continuation.resume(returning: layer.nextDrawable().map { Receipt(drawable: $0) })
                }
            }
        }
    }
}
#endif
