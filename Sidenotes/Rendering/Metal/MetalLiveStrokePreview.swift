#if !targetEnvironment(simulator)
import SwiftUI
import UIKit
import PencilKit
import Metal
import QuartzCore
import Combine

/// Le même calque est monté soit au-dessus de la toile native, soit dans
/// le plan d'encre SwiftUI composé (sous objets avant et surligneurs).
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalLiveStrokeHost: UIViewRepresentable {
    let view: UIView
    var shown = true
    func makeUIView(context: Context) -> UIView {
        view.alpha = shown ? 1 : 0
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        let alpha: CGFloat = shown ? 1 : 0
        guard uiView.alpha != alpha else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        uiView.alpha = alpha
        CATransaction.commit()
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
private final class LiveStrokeSurfaceView: UIView {
    private struct Placement {
        let surface: CAMetalLayer
        let normalized: CGRect
    }
    private var placements: [Placement] = []
    var attachmentChanged: (() -> Void)?
    var pageClip: CGRect? { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func install(_ surface: CAMetalLayer, rect: CGRect, viewport: CGRect) {
        let normalized = CGRect(x: rect.minX / viewport.width, y: rect.minY / viewport.height,
                                width: rect.width / viewport.width, height: rect.height / viewport.height)
        let placement = Placement(surface: surface, normalized: normalized)
        placements.append(placement)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.addSublayer(surface)
        place(placement)
        CATransaction.commit()
    }

    func remove(_ surface: CAMetalLayer) {
        placements.removeAll { $0.surface === surface }
        surface.removeFromSuperlayer()
    }

    private func place(_ placement: Placement) {
        let r = placement.normalized
        placement.surface.frame = CGRect(x: bounds.minX + r.minX * bounds.width,
                                         y: bounds.minY + r.minY * bounds.height,
                                         width: r.width * bounds.width,
                                         height: r.height * bounds.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for placement in placements { place(placement) }
        if let r = pageClip {
            let shape = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            shape.frame = bounds
            shape.path = CGPath(rect: CGRect(x: r.minX*bounds.width, y: r.minY*bounds.height,
                width: r.width*bounds.width, height: r.height*bounds.height), transform: nil)
            layer.mask = shape
        } else { layer.mask = nil }
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachmentChanged?()
    }
}

/// Un seul propriétaire par contact. Le feed conserve tous les points
/// stabilisés pendant le calcul/la présentation, mais seulement la dernière
/// queue. Aucun polling, aucune tâche entre deux événements ou au repos.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalLiveStrokePreview: LiveInkPreviewSession {
    let viewport: CGRect
    let pixelScale: CGFloat
    private let alignedForCache: Bool
    private let originalBounds: CGRect
    private let originalZoom: CGFloat
    private let originalWindowOrigin: CGPoint
    private let wasComposite: Bool
    private let marker: Bool
    private let combinedFactors: MarkerMetalPageCache.Snapshot?
    private weak var coordinateView: UIView?
    private weak var source: PageMarkerSource?
    private let compositor: MetalAnnotationCompositor
    private let renderer: LiveStrokeRenderer
    private let view: LiveStrokeSurfaceView
    private let color: SIMD4<Float>
    @MainActor
    private final class DrawableSurface {
        let layer: CAMetalLayer
        let crop: CGRect
        let lease: MetalAnnotationResources.DrawableLease
        var gate = RenderPresentationGate()
        init(layer: CAMetalLayer, crop: CGRect, lease: MetalAnnotationResources.DrawableLease) {
            self.layer = layer
            self.crop = crop
            self.lease = lease
        }
    }
    private var activeSurface: DrawableSurface?
    private var pendingSurface: DrawableSurface?
    private var feed = LiveStrokeFeed()
    private var replacementPending: [LiveStrokePoint]?
    private var lastReplacement: [LiveStrokePoint]?
    private var worker: Task<Void, Never>?
    private var stopped = false
    private var frozen = false
    private var finalCount: Int?
    private var finalMarkerReplacement: [LiveStrokePoint]?
    private var sealedMarkerStroke: PKStroke?
    private var transferInFlight = false
    private var attached = false
    private var observers: [AnyCancellable] = []
    private let onReady: () -> Void
    private let onFailure: () -> Void
    private(set) var offeredCount = 0
    private(set) var ready = false

    init?(target: GPenTEngine.Destination, color: UIColor, marker: Bool = false,
          onReady: @escaping () -> Void, onFailure: @escaping () -> Void) {
        guard target.markerSource.experimentalMetal, let window = target.coordinateView.window,
              let parent = target.coordinateView.superview,
              let compositor = MetalAnnotationCompositor.shared,
              RenderEnergyEnvironment.shared.refreshMemoryHeadroom(device: compositor.device) else { return nil }
        let logical = target.coordinateView.bounds
        let visible = (target.viewport ?? target.coordinateView.convert(window.bounds, from: window)).intersection(logical)
        let scale = target.zoom * window.screen.scale
        guard scale.isFinite, scale > 0, !visible.isNull, !visible.isEmpty,
              visible.minX.isFinite, visible.minY.isFinite, visible.maxX.isFinite, visible.maxY.isFinite else { return nil }
        // Aligner l'origine sur les pixels physiques (y compris les pages
        // 4:3 RG-139) ; ne jamais dégrader la résolution pour tenir le budget.
        let aligned = LiveStrokeCacheTransfer.aligned(visible, scale: scale)
        let x = aligned?.minX ?? floor(visible.minX * scale)
        let y = aligned?.minY ?? floor(visible.minY * scale)
        let w = aligned?.width ?? (ceil(visible.maxX * scale) - x)
        let h = aligned?.height ?? (ceil(visible.maxY * scale) - y)
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite,
              w >= 1, h >= 1, w <= 4096, h <= 4096,
              let grid = RenderTileGrid(width: Int(w), height: Int(h), edge: 256) else { return nil }
        let rect = CGRect(x: x / scale, y: y / scale, width: w / scale, height: h / scale)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
                .getRed(&red, green: &green, blue: &blue, alpha: &alpha),
              [red, green, blue, alpha].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              let renderer = LiveStrokeRenderer(grid: grid, smoothCurves: !marker) else { return nil }
        self.viewport = rect
        alignedForCache = aligned != nil
        pixelScale = scale
        originalBounds = logical
        originalZoom = target.zoom
        originalWindowOrigin = target.coordinateView.convert(CGPoint.zero, to: window)
        let composite = marker || target.markerSource.needsComposite
        wasComposite = composite
        self.marker = marker
        // N'admettre la fusion en une passe que si TOUT le facteur
        // commis tient dans le viewport. Limiter le coût par frame :
        // une page très dense conserve ses deux plans indépendants.
        if marker, !target.markerSource.unifiedMarkerBaseReady,
           let snapshot = target.markerSource.committedMarkerSnapshot,
           snapshot.scene.revision == target.markerSource.markerRevision,
           snapshot.scene.epoch == target.markerSource.markerEpoch,
           snapshot.paintCount == target.markerSource.paints.count,
           snapshot.scene.scale == scale, !snapshot.tiles.isEmpty,
           snapshot.tiles.allSatisfy({ rect.contains($0.rect) }),
           snapshot.tiles.count <= 16,
           snapshot.tiles.reduce(CGRect.null,{ $0.union($1.rect) }).width *
           snapshot.tiles.reduce(CGRect.null,{ $0.union($1.rect) }).height * scale * scale <= 1_000_000 {
            combinedFactors = snapshot
        } else { combinedFactors = nil }
        coordinateView = target.coordinateView
        source = target.markerSource
        self.compositor = compositor
        self.renderer = renderer
        self.color = SIMD4(Float(red), Float(green), Float(blue), Float(alpha))
        self.onReady = onReady
        self.onFailure = onFailure
        let placement = target.coordinateView.convert(rect, to: parent)
        view = LiveStrokeSurfaceView(frame: composite ? CGRect(origin: .zero, size: rect.size) : placement)
        if !logical.contains(rect) {
            let clip = rect.intersection(logical)
            view.pageClip = CGRect(x: (clip.minX-rect.minX)/rect.width, y: (clip.minY-rect.minY)/rect.height,
                                   width: clip.width/rect.width, height: clip.height/rect.height)
        }
        view.attachmentChanged = { [weak self] in self?.attachmentChanged() }
        if composite {
            target.markerSource.addLiveMetalPreview(.init(view: view, rect: rect), marker: marker)
        } else {
            view.layer.zPosition = 11.5
            parent.addSubview(view)
        }
        // Aucun réveil périodique ; les changements OS invalident le geste
        // GPU même si le stylet est momentanément immobile.
        for name in [UIApplication.willResignActiveNotification,
                     UIApplication.didReceiveMemoryWarningNotification,
                     ProcessInfo.thermalStateDidChangeNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.fail() }
                })
        }
    }

    func matches(target: GPenTEngine.Destination) -> Bool {
        guard !stopped, !frozen, coordinateView === target.coordinateView,
              source === target.markerSource, target.markerSource.needsComposite == wasComposite,
              target.coordinateView.bounds == originalBounds,
              target.zoom == originalZoom, target.coordinateView.window != nil,
              UserDefaults.standard.bool(forKey: "render.metal4.experimental"),
              RenderEnergyEnvironment.shared.profile.allowed else { return false }
        // Si un autre doigt a changé le zoom effectif du conteneur, ne
        // conserver aucun aperçu calculé dans un ancien repère.
        let physical = target.coordinateView.convert(CGRect(x: 0, y: 0, width: 1, height: 1), to: nil)
        guard let window = target.coordinateView.window else { return false }
        let origin = target.coordinateView.convert(CGPoint.zero, to: window)
        return abs(physical.width * window.screen.scale - pixelScale) < 0.01 &&
               abs(physical.height * window.screen.scale - pixelScale) < 0.01 &&
               abs(origin.x - originalWindowOrigin.x) < 0.5 &&
               abs(origin.y - originalWindowOrigin.y) < 0.5
    }

    func offer(appending points: [LiveStrokePoint], tail: [LiveStrokePoint]) -> Bool {
        guard !stopped, !frozen, offeredCount <= Int.max - points.count,
              feed.offer(appending: points, tail: tail) else { return false }
        offeredCount += points.count
        startIfNeeded()
        return true
    }

    /// Droite ou forme aimantée : remplacer uniquement sur événement,
    /// sans conserver les capsules de l'ancienne géométrie. Coalescer
    /// les mutations pendant un envoi ; jamais de queue non bornée.
    func offerReplacing(_ points: [LiveStrokePoint]) -> Bool {
        guard marker, !stopped, !frozen, !points.isEmpty, points.count <= 4096 else { return false }
        if lastReplacement == points { return true }
        lastReplacement = points
        replacementPending = points
        startIfNeeded()
        return true
    }

    /// La queue finale ne contient que les contrôles réellement reçus.
    /// La dernière span spline est dans displayed après le reçu final.
    func sealFinal(_ points: [LiveStrokePoint]) -> Bool {
        guard !marker, alignedForCache, !stopped, !frozen, finalCount == nil,
              offeredCount <= points.count,
              LiveStrokeCacheTransfer.containsAll(points, in: renderer.grid),
              offer(appending: Array(points.dropFirst(offeredCount)), tail: []) else { return false }
        finalCount = points.count
        return true
    }

    /// Le trait sérialisé est la référence, y compris le rayon moyen du
    /// marqueur et les points dupliqués pour un contact ponctuel.
    func sealMarkerFinal(_ stroke: PKStroke, original: [LiveStrokePoint], replacing: Bool) -> Bool {
        guard marker, alignedForCache, !stopped, !frozen, finalCount == nil,
              GPenMarkerRenderer.supports(stroke), !MaskedInkRaster.hasMask(stroke),
              stroke.transform == .identity, stroke.path.count > 0 else { return false }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard stroke.ink.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            .getRed(&red, green: &green, blue: &blue, alpha: &alpha),
            SIMD4(Float(red), Float(green), Float(blue), Float(alpha)) == color else { return false }
        let width = max(0.05, stroke.path.reduce(CGFloat.zero) { $0 + $1.size.width } /
                        CGFloat(stroke.path.count) * InkCalibration.ratio(.monoline))
        let canonical = stroke.path.compactMap {
            LiveStrokePoint(point:$0.location,opticalWidth:width,scale:pixelScale,origin:viewport.origin)
        }
        guard canonical.count == stroke.path.count, canonical.count <= 4096,
              LiveStrokeCacheTransfer.containsAll(canonical,in:renderer.grid) else { return false }
        if !replacing, canonical == original, offeredCount <= canonical.count,
           offer(appending:Array(canonical.dropFirst(offeredCount)),tail:[]) {
            finalCount = canonical.count
        } else {
            // Si la compression PencilKit ou la forme a modifié les
            // contrôles, recalcul GPU final, jamais un raster CPU.
            finalMarkerReplacement = canonical
            finalCount = canonical.count
        }
        sealedMarkerStroke = stroke
        return true
    }

    func beginTransfer(stroke: PKStroke) -> MetalCommittedStrokeTransfer? {
        guard frozen, let finalCount, !transferInFlight, !stopped,
              let source, (marker ? source.markerScale : source.metalInkScale) == pixelScale,
              InkOrder.isHighlight(stroke) == marker, !MaskedInkRaster.hasMask(stroke),
              viewport.contains(stroke.renderBounds.insetBy(dx: -4,dy: -4)) else { return nil }
        if marker {
            guard let sealedMarkerStroke,
                  EditorInkEquality.sameRendering([sealedMarkerStroke], [stroke]) else { return nil }
        }
        let entry = MetalCommittedStrokeTransfer(stroke: stroke, scale: pixelScale)
        transferInFlight = true
        entry.task = Task { @MainActor [self, weak entry] in
            let result = await finishCoverage(expected: finalCount)
            entry?.finish(result)
        }
        return entry
    }

    private func finishCoverage(expected: Int) async -> [RenderTile: [MetalAnnotationResources.Texture]]? {
        await worker?.value
        defer {
            renderer.reset()
            feed.reset()
            transferInFlight = false
        }
        guard !Task.isCancelled, !feed.failed, RenderEnergyEnvironment.shared.profile.allowed else { return nil }
        if let points = finalMarkerReplacement {
            renderer.reset()
            feed.reset()
            guard feed.offer(appending:points,tail:[]) else { return nil }
        }
        while let batch = feed.begin() {
            do {
                _ = try await renderer.update(appending: batch.settled, tail: batch.tail)
                guard feed.complete(batch, succeeded: true), !Task.isCancelled else { return nil }
            } catch { return nil }
        }
        guard !Task.isCancelled, feed.confirmedCount == expected,
              renderer.settledCount == expected, !feed.hasWork,
              RenderEnergyEnvironment.shared.profile.allowed else { return nil }
        var result: [RenderTile: [MetalAnnotationResources.Texture]] = [:]
        let origin = CGPoint(x: viewport.minX*pixelScale,y: viewport.minY*pixelScale)
        for key in renderer.visibleTiles {
            guard let p = LiveStrokeCacheTransfer.placement(origin: origin,local: key),
                  let coverage = renderer.coverage(for: key),
                  coverage.texture.width == LiveStrokeCacheTransfer.liveEdge,
                  coverage.texture.height == LiveStrokeCacheTransfer.liveEdge,
                  let resource = coverage.inkLayer(color: color,tilePlacement: p.rect) else { return nil }
            result[p.tile,default: []].append(resource)
        }
        return result.isEmpty ? nil : result
    }

    func freezeForHandoff() {
        guard !stopped, !frozen else { return }
        frozen = true
        if finalCount == nil {
            worker?.cancel()
            feed.reset()
            renderer.reset()
        }
        // Garder le drawable confirmé ; le suffixe final éventuel est
        // transféré hors écran sans nouvelle présentation spéculative.
        if let pendingSurface { view.remove(pendingSurface.layer) }
        pendingSurface = nil
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        replacementPending = nil
        lastReplacement = nil
        if !transferInFlight {
            worker?.cancel()
            feed.reset()
            renderer.reset()
        }
        observers.removeAll()
        view.attachmentChanged = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let activeSurface {
            activeSurface.layer.opacity = 0
            view.remove(activeSurface.layer)
        }
        if let pendingSurface {
            pendingSurface.layer.opacity = 0
            view.remove(pendingSurface.layer)
        }
        activeSurface = nil
        pendingSurface = nil
        if wasComposite {
            source?.removeLiveMetalPreview(view)
        } else {
            view.removeFromSuperview()
        }
        CATransaction.commit()
    }

    private func fail() {
        guard !stopped else { return }
        // Après la levée le modèle a déjà reçu le trait canonique ; ne
        // jamais rappeler le moteur pour un autre contact.
        if !frozen { onFailure() }
        else if source?.metalAppendPending == true { source?.invalidateMetalInk() }
        stop()
    }

    private func attachmentChanged() {
        if view.window != nil {
            attached = true
            startIfNeeded()
        } else if attached {
            fail()
        }
    }

    private func startIfNeeded() {
        guard !stopped, !frozen, worker == nil, feed.hasWork || replacementPending != nil,
              view.window != nil else { return }
        worker = Task(priority: .userInitiated) { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { worker = nil; startIfNeeded() }
        while !stopped, !frozen, !Task.isCancelled {
            if let points = replacementPending {
                replacementPending = nil
                do {
                    guard view.window != nil, source?.needsComposite == wasComposite else {
                        throw MetalAnnotationCompositor.Failure.obsolete
                    }
                    // Ne réinitialiser qu'une fois le précédent envoi
                    // confirmé. L'ancien drawable reste visible jusqu'au
                    // remplacement, même si sa couverture a été libérée.
                    feed.reset()
                    renderer.reset()
                    _ = try await renderer.update(appending: points, tail: [])
                    try Task.checkCancellation()
                    guard !stopped, !frozen else { return }
                    if replacementPending == nil { try await present() }
                } catch {
                    if !stopped, !frozen { fail() }
                    return
                }
                continue
            }
            guard let batch = feed.begin() else { return }
            do {
                guard view.window != nil, source?.needsComposite == wasComposite else {
                    throw MetalAnnotationCompositor.Failure.obsolete
                }
                let changed = try await renderer.update(appending: batch.settled, tail: batch.tail)
                try Task.checkCancellation()
                guard feed.complete(batch, succeeded: true) else { throw MetalAnnotationCompositor.Failure.obsolete }
                guard !stopped, !frozen else { return }
                if !changed.isEmpty, replacementPending == nil { try await present() }
            } catch {
                _ = feed.complete(batch, succeeded: false)
                if !stopped, !frozen { fail() }
                return
            }
        }
    }

    private func present() async throws {
        let drawableLane = RenderEnergyScheduler.drawableAdmission
        let permit = try await drawableLane.acquire(.interactive)
        defer { drawableLane.release(permit) }
        try Task.checkCancellation()
        guard !stopped, !frozen, view.window != nil, drawableLane.maySubmit(permit),
              RenderEnergyEnvironment.shared.profile.allowed else { throw MetalAnnotationCompositor.Failure.obsolete }
        let keys = renderer.visibleTiles
        var cropKeys = Set(keys)
        if let factors = combinedFactors {
            guard source?.markerRevision == factors.scene.revision,
                  source?.markerEpoch == factors.scene.epoch, source?.erasure == nil else {
                throw MetalAnnotationCompositor.Failure.obsolete
            }
            for tile in factors.tiles {
                let r = CGRect(x:(tile.rect.minX-viewport.minX)*pixelScale,
                               y:(tile.rect.minY-viewport.minY)*pixelScale,
                               width:tile.rect.width*pixelScale,height:tile.rect.height*pixelScale)
                cropKeys.formUnion(renderer.grid.tiles(intersecting:r))
            }
        }
        let existing = pendingSurface ?? activeSurface
        guard let crop = LiveStrokePresentationCrop.rect(for: Array(cropKeys), grid: renderer.grid,
                                                        previous: existing?.crop) else {
            if keys.isEmpty {
                // Une forme remplacée peut sortir entièrement du crop.
                // Ne jamais laisser l'ancien trait figé à cet emplacement.
                if let activeSurface { view.remove(activeSurface.layer) }
                if let pendingSurface { view.remove(pendingSurface.layer) }
                activeSurface = nil
                pendingSurface = nil
                return
            }
            throw MetalAnnotationCompositor.Failure.encoding
        }
        let target: DrawableSurface
        if let existing, existing.crop == crop {
            target = existing
        } else {
            // Garder le drawable ancien visible jusqu'au double reçu du
            // nouveau. Au plus deux surfaces ; un refus revient à PencilKit.
            if let pendingSurface { view.remove(pendingSurface.layer) }
            pendingSurface = nil
            guard let lease = MetalAnnotationResources.shared.reserveDrawables(
                width: Int(crop.width), height: Int(crop.height)) else {
                throw MetalAnnotationCompositor.Failure.unavailable
            }
            let layer = CAMetalLayer()
            layer.device = compositor.device
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.framebufferOnly = true
            layer.isOpaque = false
            layer.maximumDrawableCount = 2
            layer.allowsNextDrawableTimeout = true
            layer.drawableSize = crop.size
            layer.opacity = 0
            target = DrawableSurface(layer: layer, crop: crop, lease: lease)
            pendingSurface = target
            view.install(layer, rect: crop, viewport: renderer.grid.extent)
        }
        // Le lease de la surface (même annulée) survit au feedback GPU.
        defer { withExtendedLifetime(target) {} }
        var items: [MetalAnnotationCompositor.Item] = []
        if let factors = combinedFactors {
            for tile in factors.tiles {
                guard let resource = MetalAnnotationResources.shared.factor(tile) else {
                    throw MetalAnnotationCompositor.Failure.unavailable
                }
                let rect = CGRect(x:(tile.rect.minX-viewport.minX)*pixelScale-crop.minX,
                                  y:(tile.rect.minY-viewport.minY)*pixelScale-crop.minY,
                                  width:tile.rect.width*pixelScale,height:tile.rect.height*pixelScale)
                items.append(.init(resource:resource,rect:rect))
            }
        }
        for key in keys {
            guard let rect = renderer.grid.rect(for: key),
                  let coverage = renderer.coverage(for: key),
                  let resource = coverage.inkLayer(color: color) else { throw MetalAnnotationCompositor.Failure.encoding }
            items.append(.init(resource: resource,
                               rect: rect.offsetBy(dx: -crop.minX, dy: -crop.minY),
                               factorDark:combinedFactors?.scene.dark))
        }
        let id = target.gate.token
        let clear: MTLClearColor
        if let factors = combinedFactors {
            let neutral = factors.scene.dark ? 0.0 : 1.0
            clear = MTLClearColorMake(neutral,neutral,neutral,1)
        } else { clear = MTLClearColorMake(0,0,0,0) }
        try await compositor.present(layer: target.layer, size: crop.size,
            clear: clear, items: items,
            priority: .interactive, liveColor: combinedFactors == nil ? color : nil,
            stillCurrent: { !self.stopped && !self.frozen && self.view.window != nil &&
                (self.pendingSurface === target || self.activeSurface === target) &&
                self.source?.needsComposite == self.wasComposite &&
                (self.combinedFactors.map { self.source?.markerRevision == $0.scene.revision &&
                    self.source?.markerEpoch == $0.scene.epoch && self.source?.erasure == nil } ?? true) &&
                drawableLane.maySubmit(permit) },
            presented: { [weak self, weak target] in
                Task { @MainActor in
                    guard let self, let target, !self.stopped, !self.frozen, target.gate.token == id else { return }
                    target.gate.completedDrawable(id)
                    self.revealIfReady(target)
                }
            })
        guard !stopped, !frozen, target.gate.token == id else { return }
        target.gate.completedGPU(id)
        revealIfReady(target)
    }

    private func revealIfReady(_ target: DrawableSurface) {
        guard !stopped, !frozen, pendingSurface === target, target.gate.isReady, view.window != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        target.layer.opacity = 1
        if let activeSurface { view.remove(activeSurface.layer) }
        activeSurface = target
        pendingSurface = nil
        if !ready {
            ready = true
            if marker { source?.markLiveMetalMarkerReady(view,combinedRevision:combinedFactors?.scene.revision) }
            onReady()
        }
        CATransaction.commit()
    }
}
#endif
