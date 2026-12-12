#if !targetEnvironment(simulator)
import UIKit
import PencilKit
import Metal

/// Couverture immuable associée à un trait canonique exact.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalCommittedStrokeTransfer {
    let stroke: PKStroke
    let scale: CGFloat
    private(set) var result: [RenderTile: [MetalAnnotationResources.Texture]]?
    var task: Task<Void, Never>?

    init(stroke: PKStroke, scale: CGFloat) {
        self.stroke = stroke
        self.scale = scale
    }

    func finish(_ value: [RenderTile: [MetalAnnotationResources.Texture]]?) {
        if !Task.isCancelled { result = value }
        task = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        result = nil
    }

    func resolve() async -> [RenderTile: [MetalAnnotationResources.Texture]]? {
        await task?.value
        return Task.isCancelled ? nil : result
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalCommittedStrokeStore {
    private var entries: [MetalCommittedStrokeTransfer] = []
    private let limit = 8

    func insert(_ entry: MetalCommittedStrokeTransfer) {
        entries.append(entry)
        while entries.count > limit { entries.removeFirst().cancel() }
    }

    func matching(_ stroke: PKStroke, scale: CGFloat) -> MetalCommittedStrokeTransfer? {
        entries.last { $0.scale == scale && $0.stroke.path.creationDate == stroke.path.creationDate &&
            EditorInkEquality.sameRendering([$0.stroke],[stroke]) }
    }

    func reset() {
        for entry in entries { entry.cancel() }
        entries.removeAll()
    }
}
#endif
