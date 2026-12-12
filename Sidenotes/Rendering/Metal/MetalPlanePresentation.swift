#if !targetEnvironment(simulator)
import SwiftUI
import Metal
import QuartzCore
import Combine

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalPlaneRequest {
    enum Kind: Int, Sendable { case ink, multiply, screen }
    @MainActor enum Input {
        case raster(PageInkRaster)
        case tile(MetalPlaneTile)
        case blendedFactor(MetalPlaneTile, dark: Bool)
        case resource(MetalAnnotationResources.Texture, CGRect)

        var identity: ObjectIdentifier {
            switch self {
            case .raster(let raster): return ObjectIdentifier(raster.image)
            case .tile(let tile), .blendedFactor(let tile, _): return ObjectIdentifier(tile.resource.texture)
            case .resource(let resource, _): return ObjectIdentifier(resource.texture)
            }
        }
        var rect: CGRect {
            switch self {
            case .raster(let raster): return raster.rect
            case .tile(let tile), .blendedFactor(let tile, _): return tile.rect
            case .resource(_, let rect): return rect
            }
        }
        var factorDark: Bool? {
            if case .blendedFactor(_, let dark) = self { return dark }
            return nil
        }
    }

    struct ItemKey: Equatable, Sendable {
        let identity: ObjectIdentifier
        let rect: CGRect
        var factorDark: Bool? = nil
    }
    struct Key: Equatable, Sendable {
        let kind: Kind
        let size: CGSize
        let scale: CGFloat
        let items: [ItemKey]
        let mask: ObjectIdentifier?
        var coveredViewport: CGRect? = nil
        var opaqueBackdrop: SIMD4<Double>? = nil
        var origin: CGPoint = .zero
    }

    let kind: Kind
    let size: CGSize
    let scale: CGFloat
    let inputs: [Input]
    let erasure: CGPath?
    var origin: CGPoint = .zero
    var interactive = false
    var coveredViewport: CGRect? = nil
    var opaqueBackdrop: SIMD4<Double>? = nil
    var key: Key {
        Key(kind: kind, size: size, scale: scale,
            items: inputs.map { ItemKey(identity: $0.identity, rect: $0.rect.offsetBy(dx: -origin.x, dy: -origin.y), factorDark: $0.factorDark) },
            mask: erasure.map { ObjectIdentifier($0) }, coveredViewport: coveredViewport, opaqueBackdrop: opaqueBackdrop, origin: origin)
    }

    var clear: MTLClearColor {
        if let c = opaqueBackdrop { return MTLClearColorMake(c.x, c.y, c.z, c.w) }
        switch kind {
        case .ink: return MTLClearColorMake(0, 0, 0, 0)
        case .multiply: return MTLClearColorMake(1, 1, 1, 1)
        case .screen: return MTLClearColorMake(0, 0, 0, 1)
        }
    }
}

/// Calque de présentation à la demande. Le chemin de référence reste
/// visible tant que le GPU ET le drawable ne sont pas confirmés pour la
/// requête exacte. Pas de CADisplayLink, ni d'attente de GPU sur MainActor.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalPlaneUIView: UIView {
    private var surface: CAMetalLayer?
    private var reservation: MetalAnnotationResources.DrawableLease?
    private var requested: MetalPlaneRequest?
    private var gate = RenderPresentationGate()
    private var pending = false
    private var worker: Task<Void, Never>?
    private var textures: [ObjectIdentifier: MetalAnnotationResources.Texture] = [:]
    private var rasterOwners: [ObjectIdentifier: UIImage] = [:]
    private var onReady: ((MetalPlaneRequest.Key?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ request: MetalPlaneRequest?, show: Bool, ready: @escaping (MetalPlaneRequest.Key?) -> Void) {
        onReady = ready
        if requested?.key != request?.key {
            gate.invalidate()
            worker?.cancel()
            requested = request
            pending = request != nil
            if request == nil { releaseSurfaces() }
        }
        // Basculer le calque dans la même mise à jour SwiftUI que le repli,
        // plutôt que l'afficher au callback avant le retrait du repli.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface?.opacity = show && gate.isReady ? 1 : 0
        CATransaction.commit()
        startIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            gate.invalidate()
            worker?.cancel()
            pending = requested != nil
            releaseSurfaces()
            Task { @MainActor [weak self] in self?.onReady?(nil) }
        } else { startIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface?.frame = bounds
        CATransaction.commit()
        startIfNeeded()
    }

    func suspend() {
        gate.invalidate()
        worker?.cancel()
        pending = false
        requested = nil
        releaseSurfaces()
    }

    private func releaseSurfaces() {
        surface?.opacity = 0
        surface?.removeFromSuperlayer()
        surface = nil
        reservation = nil
        textures.removeAll()
        rasterOwners.removeAll()
    }

    private func startIfNeeded() {
        guard worker == nil, pending, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        worker = Task(priority: .userInitiated) { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { worker = nil; startIfNeeded() }
        while !Task.isCancelled, pending, let request = requested, window != nil {
            pending = false
            let id = gate.token
            do {
                try await render(request, id: id)
            } catch {
                if id == gate.token {
                    gate.invalidate()
                    releaseSurfaces()
                    onReady?(nil)
                }
                // Une erreur ne programme jamais de retry automatique.
            }
        }
    }

    private func render(_ request: MetalPlaneRequest, id: UUID) async throws {
        guard let compositor = MetalAnnotationCompositor.shared,
              request.scale.isFinite, request.scale > 0 else { throw MetalAnnotationCompositor.Failure.unavailable }
        let w = UnifiedPageCompositionPlan.pixelCeiling(request.size.width * request.scale)
        let h = UnifiedPageCompositionPlan.pixelCeiling(request.size.height * request.scale)
        guard w.isFinite, h.isFinite, w > 0, h > 0, w <= 4096, h <= 4096,
              w * h <= 8_000_000 else { throw MetalAnnotationCompositor.Failure.unavailable }
        // Un seul présentateur peut préparer/acquérir un drawable. Il ne
        // monopolise pas le compute pendant l'attente de Core Animation.
        guard RenderEnergyEnvironment.shared.refreshMemoryHeadroom(device: compositor.device) else {
            throw MetalAnnotationCompositor.Failure.unavailable
        }
        let drawableLane = RenderEnergyScheduler.drawableAdmission
        let priority: RenderEnergyQueue.Priority = request.interactive ? .interactive : .maintenance
        let drawablePermit = try await drawableLane.acquire(priority)
        defer { drawableLane.release(drawablePermit) }
        let scheduler = RenderEnergyScheduler.shared
        let permit = try await scheduler.acquire(priority)
        var preparing = true
        defer { if preparing { scheduler.release(permit) } }
        try Task.checkCancellation()
        guard gate.token == id, window != nil, scheduler.maySubmit(permit),
              drawableLane.maySubmit(drawablePermit) else { throw MetalAnnotationCompositor.Failure.obsolete }
        let drawableSize = CGSize(width: w, height: h)
        let resources = MetalAnnotationResources.shared
        let target: CAMetalLayer
        if let existing = surface, existing.drawableSize == drawableSize {
            target = existing
        } else {
            releaseSurfaces()
            guard let lease = resources.reserveDrawables(width: Int(w), height: Int(h)) else {
                throw MetalAnnotationCompositor.Failure.unavailable
            }
            let next = CAMetalLayer()
            next.device = compositor.device
            next.pixelFormat = .bgra8Unorm
            next.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            next.framebufferOnly = true
            next.isOpaque = false
            next.maximumDrawableCount = 2
            next.allowsNextDrawableTimeout = true
            next.drawableSize = drawableSize
            next.frame = bounds
            next.opacity = 0
            layer.addSublayer(next)
            surface = next
            reservation = lease
            target = next
        }
        // Un résultat de page opaque permet au compositeur système
        // d'écarter les couches de référence recouvertes.
        target.isOpaque = request.opaqueBackdrop != nil
        var items: [MetalAnnotationCompositor.Item] = []
        try Task.checkCancellation()
        var retained: [ObjectIdentifier: MetalAnnotationResources.Texture] = [:]
        var owners: [ObjectIdentifier: UIImage] = [:]
        for input in request.inputs {
            let resource: MetalAnnotationResources.Texture?
            switch input {
            case .raster(let raster):
                resource = rasterOwners[input.identity] === raster.image ? textures[input.identity] : resources.ink(raster.image, device: compositor.device)
                owners[input.identity] = raster.image
            case .tile(let tile), .blendedFactor(let tile, _):
                resource = resources.factor(tile)
            case .resource(let texture, _):
                resource = texture
            }
            guard let resource else { throw MetalAnnotationCompositor.Failure.unavailable }
            retained[input.identity] = resource
            items.append(.init(resource: resource, rect: input.rect.offsetBy(dx: -request.origin.x, dy: -request.origin.y), factorDark: input.factorDark))
        }
        var pathErasure: (MetalBufferPool.Allocation, CGRect)?
        if let erasure = request.erasure {
            let page = CGRect(origin: request.origin, size: request.size)
            if erasure.boundingBoxOfPath.intersects(page) {
                if let (geometry, rect) = resources.erasureGeometry(erasure, page: page, scale: request.scale,
                                                                  device: compositor.device) {
                    pathErasure = (geometry, rect.offsetBy(dx: -request.origin.x, dy: -request.origin.y))
                } else {
                    guard let (resource, rect) = resources.mask(erasure, page: page, scale: request.scale,
                                                               device: compositor.device) else {
                        throw MetalAnnotationCompositor.Failure.unavailable
                    }
                    items.append(.init(resource: resource, rect: rect.offsetBy(dx: -request.origin.x, dy: -request.origin.y), erases: true))
                }
            }
        }
        textures = retained
        rasterOwners = owners
        // Une allocation de drawable reste comptée si l'UI retire le calque
        // pendant la commande. Les textures sont retenues par les items.
        let lease = reservation
        defer { withExtendedLifetime(lease) {} }
        guard scheduler.maySubmit(permit), drawableLane.maySubmit(drawablePermit) else {
            throw MetalAnnotationCompositor.Failure.obsolete
        }
        preparing = false
        scheduler.release(permit)
        try await compositor.present(layer: target, size: request.size, clear: request.clear, items: items,
            priority: priority, pathErasure: pathErasure, stillCurrent: { self.gate.token == id && self.window != nil && self.surface === target &&
                drawableLane.maySubmit(drawablePermit) },
            presented: { [weak self] in
                Task { @MainActor in
                    guard let self, self.gate.token == id else { return }
                    self.gate.completedDrawable(id)
                    self.publishIfReady()
                }
            })
        guard gate.token == id else { return }
        gate.completedGPU(id)
        publishIfReady()
    }

    private func publishIfReady() {
        guard gate.isReady, let request = requested, surface != nil, window != nil else { return }
        onReady?(request.key)
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
private struct MetalPlaneRepresentable: UIViewRepresentable {
    let request: MetalPlaneRequest?
    let show: Bool
    let ready: (MetalPlaneRequest.Key?) -> Void
    func makeUIView(context: Context) -> MetalPlaneUIView { MetalPlaneUIView(frame: .zero) }
    func updateUIView(_ uiView: MetalPlaneUIView, context: Context) { uiView.update(request, show: show, ready: ready) }
    static func dismantleUIView(_ uiView: MetalPlaneUIView, coordinator: ()) { uiView.suspend() }
}

/// Repli instantané si révision, géométrie, visibilité ou état thermique
/// changent. La seule différence entre les deux moteurs est l'affichage.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalPlanePresentation<Fallback: View>: View {
    let request: MetalPlaneRequest?
    let visible: Bool
    var allowsNewWork = true
    var onDisplayed: ((Bool) -> Void)? = nil
    @ViewBuilder let fallback: () -> Fallback
    @Environment(\.scenePhase) private var phase
    private let energy = RenderEnergyEnvironment.shared
    @State private var memorySuspended = false

    var body: some View {
        let eligible = visible && phase == .active && energy.profile.allowed && !memorySuspended
        Group {
            if eligible, let request {
                MetalAdmittedPlane(request: request, allowsNewWork: allowsNewWork, onDisplayed: onDisplayed, fallback: fallback)
            } else {
                fallback()
            }
        }
        .onChange(of: request?.key) { _, _ in memorySuspended = false }
        .onChange(of: visible) { _, _ in memorySuspended = false }
        .onChange(of: energy.pressureEpoch) { _, _ in memorySuspended = true }
        .allowsHitTesting(false)
    }
}

/// La disponibilité de l'image appartient au montage courant du calque,
/// pas à la tuile qui peut survivre à un démontage/remontage (scroll,
/// pression mémoire, arrière-plan). Un nouveau montage commence en repli.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
private struct MetalAdmittedPlane<Fallback: View>: View {
    let request: MetalPlaneRequest
    let allowsNewWork: Bool
    let onDisplayed: ((Bool) -> Void)?
    @ViewBuilder let fallback: () -> Fallback
    @State private var ready: MetalPlaneRequest.Key?

    var body: some View {
        let admitted = allowsNewWork || ready == request.key
        let displayed = admitted && ready == request.key
        ZStack {
            if !displayed { fallback() }
            if admitted {
                MetalPlaneRepresentable(request: request, show: displayed) { key in ready = key }
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: admitted) { _, value in if !value { ready = nil } }
        .onChange(of: displayed, initial: true) { _, value in onDisplayed?(value) }
        .onDisappear { onDisplayed?(false) }
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalInkOverlay: View {
    let source: PageMarkerSource

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                MetalCachedInkPlane(source: source, size: geometry.size) {
                    ErasableInkLayer(erasure: source.erasure) {
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            if let tiles = source.writingTiles {
                                ForEach(tiles, id: \.key) { tile in tile.raster.view }
                            } else if let ink = source.writingRaster { ink.view }
                        }
                    }
                }
                ErasableInkLayer(erasure: source.erasure) {
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        if let preview = source.previewRaster { preview.view }
                        ForEach(source.liveMetalPreviews, id: \.view) { live in
                            MetalLiveStrokeHost(view: live.view)
                                .frame(width: live.rect.width, height: live.rect.height)
                                .position(x: live.rect.midX, y: live.rect.midY)
                        }
                    }
                }
            }
        }
        .onAppear { source.updateExperimentalInteraction() }
        .onDisappear { source.endExperimentalInteraction() }
        .allowsHitTesting(false)
    }
}
#endif
