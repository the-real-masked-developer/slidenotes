#if !targetEnvironment(simulator)
import SwiftUI
import UIKit
import Metal
import QuartzCore
import Combine

/// Le même calque est monté soit au-dessus de la toile native, soit dans
/// le plan d'encre SwiftUI composé (sous objets avant et surligneurs).
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalLiveStrokeHost: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
private final class LiveStrokeSurfaceView: UIView {
    let surface = CAMetalLayer()
    var attachmentChanged: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        surface.isOpaque = false
        surface.opacity = 0
        layer.addSublayer(surface)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = bounds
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
    private let originalBounds: CGRect
    private let originalZoom: CGFloat
    private let wasComposite: Bool
    private weak var coordinateView: UIView?
    private weak var source: PageMarkerSource?
    private let compositor: MetalAnnotationCompositor
    private let renderer: LiveStrokeRenderer
    private let view: LiveStrokeSurfaceView
    private let color: SIMD4<Float>
    private var reservation: MetalAnnotationResources.DrawableLease?
    private var feed = LiveStrokeFeed()
    private var worker: Task<Void, Never>?
    private var gate = RenderPresentationGate()
    private var stopped = false
    private var attached = false
    private var observers: [AnyCancellable] = []
    private let onReady: () -> Void
    private let onFailure: () -> Void
    private(set) var offeredCount = 0
    private(set) var ready = false

    init?(target: GPenTEngine.Destination, color: UIColor,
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
        let x = floor(visible.minX * scale), y = floor(visible.minY * scale)
        let w = ceil(visible.maxX * scale) - x, h = ceil(visible.maxY * scale) - y
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite,
              w >= 1, h >= 1, w <= 4096, h <= 4096, w * h <= 8_000_000,
              let grid = RenderTileGrid(width: Int(w), height: Int(h), edge: 256) else { return nil }
        let rect = CGRect(x: x / scale, y: y / scale, width: w / scale, height: h / scale)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
                .getRed(&red, green: &green, blue: &blue, alpha: &alpha),
              [red, green, blue, alpha].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              let lease = MetalAnnotationResources.shared.reserveDrawables(width: grid.width, height: grid.height),
              let renderer = LiveStrokeRenderer(grid: grid) else { return nil }
        self.viewport = rect
        pixelScale = scale
        originalBounds = logical
        originalZoom = target.zoom
        wasComposite = target.markerSource.needsComposite
        coordinateView = target.coordinateView
        source = target.markerSource
        self.compositor = compositor
        self.renderer = renderer
        self.color = SIMD4(Float(red), Float(green), Float(blue), Float(alpha))
        reservation = lease
        self.onReady = onReady
        self.onFailure = onFailure
        let placement = target.coordinateView.convert(rect, to: parent)
        view = LiveStrokeSurfaceView(frame: wasComposite ? CGRect(origin: .zero, size: rect.size) : placement)
        view.surface.device = compositor.device
        view.surface.pixelFormat = .bgra8Unorm
        view.surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.surface.framebufferOnly = true
        view.surface.maximumDrawableCount = 2
        view.surface.allowsNextDrawableTimeout = true
        view.surface.drawableSize = CGSize(width: grid.width, height: grid.height)
        view.attachmentChanged = { [weak self] in self?.attachmentChanged() }
        if wasComposite {
            target.markerSource.setLiveMetalPreview(.init(view: view, rect: rect))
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
        guard !stopped, coordinateView === target.coordinateView,
              source === target.markerSource, target.markerSource.needsComposite == wasComposite,
              target.coordinateView.bounds == originalBounds,
              target.zoom == originalZoom, target.coordinateView.window != nil,
              UserDefaults.standard.bool(forKey: "render.metal4.experimental"),
              RenderEnergyEnvironment.shared.profile.allowed else { return false }
        // Si un autre doigt a changé le zoom effectif du conteneur, ne
        // conserver aucun aperçu calculé dans un ancien repère.
        let physical = target.coordinateView.convert(CGRect(x: 0, y: 0, width: 1, height: 1), to: nil)
        guard let window = target.coordinateView.window else { return false }
        return abs(physical.width * window.screen.scale - pixelScale) < 0.01 &&
               abs(physical.height * window.screen.scale - pixelScale) < 0.01
    }

    func offer(appending points: [LiveStrokePoint], tail: [LiveStrokePoint]) -> Bool {
        guard !stopped, offeredCount <= Int.max - points.count,
              feed.offer(appending: points, tail: tail) else { return false }
        offeredCount += points.count
        startIfNeeded()
        return true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        gate.invalidate()
        worker?.cancel()
        feed.reset()
        renderer.reset()
        observers.removeAll()
        view.attachmentChanged = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.surface.opacity = 0
        view.removeFromSuperview()
        if wasComposite, source?.liveMetalPreview?.view === view {
            source?.setLiveMetalPreview(nil)
        }
        CATransaction.commit()
        reservation = nil
    }

    private func fail() {
        guard !stopped else { return }
        // Le moteur restaure le trait entier par le chemin historique.
        onFailure()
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
        guard !stopped, worker == nil, feed.hasWork, view.window != nil else { return }
        worker = Task(priority: .userInitiated) { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { worker = nil; startIfNeeded() }
        while !stopped, !Task.isCancelled, let batch = feed.begin() {
            do {
                guard view.window != nil, source?.needsComposite == wasComposite else {
                    throw MetalAnnotationCompositor.Failure.obsolete
                }
                let changed = try await renderer.update(appending: batch.settled, tail: batch.tail)
                try Task.checkCancellation()
                guard !stopped else { return }
                if !changed.isEmpty {
                    try await present()
                }
                guard feed.complete(batch, succeeded: true) else { throw MetalAnnotationCompositor.Failure.obsolete }
            } catch {
                _ = feed.complete(batch, succeeded: false)
                if !stopped { fail() }
                return
            }
        }
    }

    private func present() async throws {
        let drawableLane = RenderEnergyScheduler.drawableAdmission
        let permit = try await drawableLane.acquire(.interactive)
        defer { drawableLane.release(permit) }
        let lease = reservation
        defer { withExtendedLifetime(lease) {} }
        try Task.checkCancellation()
        guard !stopped, view.window != nil, drawableLane.maySubmit(permit),
              RenderEnergyEnvironment.shared.profile.allowed else { throw MetalAnnotationCompositor.Failure.obsolete }
        var items: [MetalAnnotationCompositor.Item] = []
        for key in renderer.visibleTiles {
            guard let rect = renderer.grid.rect(for: key),
                  let coverage = renderer.coverage(for: key),
                  let resource = coverage.inkLayer(color: color) else { throw MetalAnnotationCompositor.Failure.encoding }
            items.append(.init(resource: resource, rect: rect))
        }
        let id = gate.token
        try await compositor.present(layer: view.surface,
            size: CGSize(width: renderer.grid.width, height: renderer.grid.height),
            clear: MTLClearColorMake(0, 0, 0, 0), items: items,
            priority: .interactive, liveColor: color,
            stillCurrent: { !self.stopped && self.view.window != nil && self.gate.token == id &&
                self.source?.needsComposite == self.wasComposite && drawableLane.maySubmit(permit) },
            presented: { [weak self] in
                Task { @MainActor in
                    guard let self, !self.stopped, self.gate.token == id else { return }
                    self.gate.completedDrawable(id)
                    self.revealIfReady()
                }
            })
        guard !stopped, gate.token == id else { return }
        gate.completedGPU(id)
        revealIfReady()
    }

    private func revealIfReady() {
        guard !stopped, !ready, gate.isReady, view.window != nil else { return }
        ready = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.surface.opacity = 1
        onReady()
        CATransaction.commit()
    }
}
#endif
