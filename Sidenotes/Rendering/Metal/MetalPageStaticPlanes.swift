#if !targetEnvironment(simulator)
import SwiftUI
import CoreGraphics
import Metal
import Observation

/// Instantané des sources non manuscrites de la page. L'identité ne
/// dépend ni des traits, ni du surligneur, ni des points du contact.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalPageStaticContent {
    struct Key: Equatable {
        let size: CGSize
        let paper: PaperStyle
        let tone: PaperTone
        let text: String
        let blocks: [PageBlock]
        let boxes: [TextBox]
        let images: [PageImage]
        let photos: [SlidePhoto]
        let tables: [PageTable]
        let richText: NSAttributedString?
        let keyboardMargin: CGFloat
        let minHeight: CGFloat
        let lecture: LectureTemplate?
        let appearance: LectureNoteAppearance?
        let overrides: [Int: LectureNoteOverride]
        let lectureHints: Bool
        let legacyNoteFrames: Bool
        let cropped: ObjectIdentifier?
        let pdf: ObjectIdentifier?
        let blockFiles: [UUID: ObjectIdentifier]
        let imageFiles: [UUID: ObjectIdentifier]
        let photoFiles: [UUID: ObjectIdentifier]
    }
    let content: PageContent
    let boxes: [TextBox]
    let key: Key

    init(content: PageContent, boxes: [TextBox], size: CGSize) {
        self.content = content
        self.boxes = boxes
        key = Key(size: size, paper: content.paper, tone: content.tone,
                  text: content.text, blocks: content.blocks, boxes: boxes,
                  images: content.images, photos: content.photos, tables: content.tables,
                  richText: content.richText.map { NSAttributedString(attributedString: $0) },
                  keyboardMargin: content.keyboardMargin, minHeight: content.minHeight,
                  lecture: content.lecture, appearance: content.lectureNoteAppearance,
                  overrides: content.lectureNoteOverrides, lectureHints: content.lectureHints,
                  legacyNoteFrames: LectureTemplate.legacyNoteAppearance.visible,
                  cropped: content.cropped.map { ObjectIdentifier($0) },
                  pdf: content.pdfPage.map { ObjectIdentifier($0) },
                  blockFiles: content.blockImages.mapValues { ObjectIdentifier($0) },
                  imageFiles: content.imageFiles.mapValues { ObjectIdentifier($0) },
                  photoFiles: content.photoFiles.mapValues { ObjectIdentifier($0) })
    }

    var hasForeground: Bool { content.images.contains { $0.plane == 2 } }

    /// Utiliser exactement les vues d'affichage/export existantes. Ne
    /// pas implémenter une seconde mise en page des PDF ou du texte.
    func backView() -> some View {
        PageContentView(content: content, textBoxes: boxes, includeForegroundImages: false,
                        editorHeight: key.size.height)
            .frame(width: key.size.width, height: key.size.height, alignment: .topLeading)
    }

    func frontView() -> some View {
        PageObjectsLayer(content: content, plane: 2)
            .frame(width: key.size.width, height: key.size.height, alignment: .topLeading)
    }
}

/// Deux textures au plus pour la région demandée, conservées entre les
/// changements d'encre. Les pixels sont dérivés ; aucune écriture disque.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor @Observable
final class MetalPageStaticCache {
    struct EnvironmentKey: Equatable {
        let dynamicType: DynamicTypeSize
        let direction: LayoutDirection
        let locale: Locale
        let colorScheme: ColorScheme
    }
    struct Demand: Equatable {
        let page: MetalPageStaticContent.Key
        let region: CGRect
        let scale: CGFloat
        let environment: EnvironmentKey
    }
    struct Snapshot {
        let demand: Demand
        // Retenir les sources immuables : leurs identités d'objet ne
        // peuvent pas être réutilisées pendant la vie du snapshot.
        let source: MetalPageStaticContent
        let back: MetalAnnotationResources.Texture
        let front: MetalAnnotationResources.Texture?
    }
    private(set) var snapshot: Snapshot?
    private(set) var failed: Demand?
    private var generation = UUID()
    private(set) var preparations = 0

    func demand(for page: MetalPageStaticContent, viewport: CGRect, scale: CGFloat,
                environment: EnvironmentKey) -> Demand? {
        if let old = snapshot?.demand, old.page == page.key, old.scale == scale,
           old.environment == environment,
           RenderViewportRegion.covers(old.region, viewport: viewport) { return old }
        guard let region = RenderViewportRegion.coverage(viewport: viewport, page: page.key.size,
                    scale: scale, tileEdge: InkRegionIndex.tilePixels) else { return nil }
        return Demand(page: page.key, region: region, scale: scale, environment: environment)
    }

    func suspend() {
        generation = UUID()
        snapshot = nil
        failed = nil
    }

    func prepare(_ demand: Demand, source: MetalPageStaticContent,
                 stillCurrent: @MainActor () -> Bool) async {
        guard snapshot?.demand != demand, failed != demand,
              demand.page == source.key, stillCurrent(), !Task.isCancelled,
              let compositor = MetalAnnotationCompositor.shared else { return }
        let token = UUID()
        generation = token
        // Libérer les anciennes surfaces avant une nouvelle admission.
        snapshot = nil
        failed = nil
        let scheduler = RenderEnergyScheduler.shared
        do {
            let permit = try await scheduler.acquire(.maintenance)
            defer { scheduler.release(permit) }
            try Task.checkCancellation()
            guard generation == token, stillCurrent(), scheduler.maySubmit(permit),
                  RenderEnergyEnvironment.shared.refreshMemoryHeadroom(device: compositor.device) else { return }
            let region = demand.region
            let scale = demand.scale
            let env = demand.environment
            let resources = MetalAnnotationResources.shared
            func capture<V: View>(_ view: V, opaque: Bool) -> MetalAnnotationResources.Texture? {
                let cropped = view
                    .environment(\.dynamicTypeSize, env.dynamicType)
                    .environment(\.layoutDirection, env.direction)
                    .environment(\.locale, env.locale)
                    .environment(\.colorScheme, env.colorScheme)
                    .offset(x: -region.minX, y: -region.minY)
                    .frame(width: region.width, height: region.height, alignment: .topLeading)
                    .clipped()
                return resources.staticPlane(cropped, size: region.size, scale: scale,
                                             opaque: opaque, device: compositor.device)
            }
            guard let back = capture(source.backView(), opaque: true) else {
                if generation == token { failed = demand }; return
            }
            var front: MetalAnnotationResources.Texture?
            if source.hasForeground {
                try Task.checkCancellation()
                guard generation == token, stillCurrent(), scheduler.maySubmit(permit) else { return }
                guard let layer = capture(source.frontView(), opaque: false) else {
                    if generation == token { failed = demand }; return
                }
                front = layer
            }
            try Task.checkCancellation()
            guard generation == token, stillCurrent(), scheduler.maySubmit(permit) else { return }
            preparations += 1
            snapshot = Snapshot(demand: demand, source: source, back: back, front: front)
        } catch {
            // Annulation normale (geste, viewport, scène) : pas de retry.
        }
    }

    /// Fond/objets inférieurs, encre, objets supérieurs, facteur :
    /// une seule passe opaque, jamais une gomme sur le fond.
    func request(demand: Demand, ink: MetalInkPageCache.Snapshot?,
                 markers: MarkerMetalPageCache.Snapshot?, needsInk: Bool,
                 writingRevision: UInt64, writingScale: CGFloat,
                 markerScene: MarkerMetalScene, markerCount: Int) -> MetalPlaneRequest? {
        guard let layers = snapshot, layers.demand == demand else { return nil }
        if markerCount > 0 {
            guard let markers, markers.scene == markerScene, markers.paintCount == markerCount,
                  UnifiedPageCompositionPlan.covers(markers.coverage, region: demand.region,
                                                    page: demand.page.size) else { return nil }
        }
        if needsInk {
            guard let ink, ink.scene.revision == writingRevision,
                  ink.scene.scale == writingScale, ink.scene.size == demand.page.size,
                  UnifiedPageCompositionPlan.covers(ink.coverage, region: demand.region,
                                                   page: demand.page.size) else { return nil }
        }
        let region = demand.region
        var inputs: [MetalPlaneRequest.Input] = [.resource(layers.back, region)]
        if needsInk, let ink {
            inputs += ink.tiles.filter { $0.rect.intersects(region) }.map { .resource($0.resource, $0.rect) }
        }
        if let front = layers.front { inputs.append(.resource(front, region)) }
        if markerCount > 0, let markers {
            inputs += markers.tiles.filter { $0.rect.intersects(region) }
                .map { .blendedFactor($0, dark: markerScene.dark) }
        }
        return MetalPlaneRequest(kind: .ink, size: region.size, scale: demand.scale,
                                 inputs: inputs, erasure: nil, origin: region.origin,
                                 coveredViewport: region, opaqueBackdrop: SIMD4<Double>(1,1,1,1))
    }
}
#endif
