#if !targetEnvironment(simulator)
import Foundation
import CoreGraphics

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalPlaneTile {
    let key: RenderTile
    let version: UInt64
    let resource: Metal4TileRenderer.Resource
    let rect: CGRect
}
#endif
