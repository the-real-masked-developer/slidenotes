import SwiftUI
import PencilKit

/// Classification durable des annotations, indépendante de l'ordre de composition.
enum InkOrder {
    /// Les stylos Sidenotes sont opaques ; le surligneur GPen T utilise
    /// une encre translucide. PencilKit peut convertir monoline en pen lors
    /// d'un aller-retour PKDrawing (observé en CI sur iPad simulé).
    /// Reconnaître les deux représentations sans réécrire les carnets.
    static func isGPenMarker(_ s: PKStroke) -> Bool {
        let type = s.ink.inkType
        return (type == .monoline || type == .pen) && s.ink.color.cgColor.alpha < 0.9
    }

    /// Surligneur natif ou GPen T, avant comme après sérialisation.
    static func isHighlight(_ s: PKStroke) -> Bool {
        s.ink.inkType == .marker || isGPenMarker(s)
    }
}

/// Une page affichée : contenu (SwiftUI) dessous, toile d'encre dessus.
final class PageCell: UIView, PKCanvasViewDelegate {
    let host: UIHostingController<EditorPageView>
    let frontHost: UIHostingController<PageFrontImagesView>
    let chromeHost: UIHostingController<PageSelectionChrome>
    let markerSource: PageMarkerSource
    private var metalInkHost: UIHostingController<AnyView>?
    let ink = PageInkView()
    let capture = PageInkView()
    /// Repère de page unique, identique au contenu SwiftUI (origine logique, transformée par UIKit).
    let coordinateView = UIView()

    /// Page importée d'un PDF : dessinée sous le contenu, en tuiles nettes (voir `PDFTileView`).
    private(set) var pdfView: PDFTileView?
    private var pdfDocument: CGPDFDocument?
    private let pdfTiles: PagePDFTileState
    private var coverFallback: UIImageView?

    /// Couverture : redessinée (en vectoriel) quand son titre, sa couleur, son style ou son étiquette changent.
    private weak var model: NotebookEditorModel?
    private let pageID: UUID
    private let isCover: Bool
    // Le raster composé reste visible jusqu'au signal de fin de rendu natif.
    // Si UIKit ne rend pas une toile transparente, le chemin composé reste sûr.
    private var pendingNativeInk: PKDrawing?
    private struct LiveHandoff {
        let id: UUID
        let expected: PKDrawing
        let session: any LiveInkPreviewSession
    }
    private var liveHandoffs: [LiveHandoff] = []
    private var pendingLiveHandoff: LiveHandoff? { liveHandoffs.last }
    private var liveHandoffDeadline: Task<Void, Never>?
    var appliedInkRevision: String?
    var toolConfigured = false
    var isPreparingNativeInk: Bool { pendingNativeInk != nil }

    init(model: NotebookEditorModel, pageID: UUID) {
        #if !targetEnvironment(simulator)
        let useMetal: Bool
        if #available(iOS 26.0, macCatalyst 26.0, *) {
            useMetal = UserDefaults.standard.bool(forKey: "render.metal4.experimental") && MetalAnnotationCompositor.hardwareSupported
        } else { useMetal = false }
        #else
        let useMetal = false
        #endif
        let source = PageMarkerSource(experimentalMetal: useMetal)
        markerSource = source
        let pdfTiles = PagePDFTileState()
        self.pdfTiles = pdfTiles
        host = UIHostingController(rootView: EditorPageView(model: model, pageID: pageID, source: source, pdfTiles: pdfTiles))
        frontHost = UIHostingController(rootView: PageFrontImagesView(model: model, pageID: pageID))
        chromeHost = UIHostingController(rootView: PageSelectionChrome(model: model, pageID: pageID, experimentalMetal: useMetal))
        self.model = model
        self.pageID = pageID
        isCover = model.slide(pageID)?.isCover ?? false
        pdfDocument = model.pdfDocument(pageID) ?? model.coverDocument(pageID)
        super.init(frame: .zero)
        host.view.backgroundColor = pdfDocument == nil ? .white : .clear
        host.safeAreaRegions = []
        addSubview(host.view)
        frontHost.safeAreaRegions = []
        frontHost.view.backgroundColor = .clear
        frontHost.view.isOpaque = false
        frontHost.view.isUserInteractionEnabled = false
        frontHost.view.layer.zPosition = 12
        addSubview(frontHost.view)
        chromeHost.safeAreaRegions = []
        chromeHost.view.backgroundColor = .clear
        chromeHost.view.isOpaque = false
        chromeHost.view.isUserInteractionEnabled = false
        chromeHost.view.layer.zPosition = 20

        ink.pageID = pageID
        ink.delegate = self
        ink.backgroundColor = .clear
        ink.isOpaque = false
        ink.overrideUserInterfaceStyle = .light          // couleurs d'encre exactes sur papier blanc
        ink.isScrollEnabled = false
        ink.bounces = false
        ink.showsVerticalScrollIndicator = false
        ink.showsHorizontalScrollIndicator = false
        ink.contentInsetAdjustmentBehavior = .never
        ink.pinchGestureRecognizer?.isEnabled = false    // le zoom est celui du carnet
        ink.clipsToBounds = true
        addSubview(ink)
        #if !targetEnvironment(simulator)
        if useMetal, #available(iOS 26.0, macCatalyst 26.0, *) {
            let cached = UIHostingController(rootView: AnyView(MetalNativeInkHost(source: source)))
            cached.safeAreaRegions = []
            cached.view.backgroundColor = .clear
            cached.view.isOpaque = false
            cached.view.isUserInteractionEnabled = false
            cached.view.layer.zPosition = 10.5
            metalInkHost = cached
            addSubview(cached.view)
        }
        #endif

        for v in [capture] {
            v.pageID = pageID
            v.isCapture = true
            v.backgroundColor = .clear
            v.isOpaque = false
            v.overrideUserInterfaceStyle = .light
            v.isScrollEnabled = false
            v.bounces = false
            v.showsVerticalScrollIndicator = false
            v.showsHorizontalScrollIndicator = false
            v.contentInsetAdjustmentBehavior = .never
            v.pinchGestureRecognizer?.isEnabled = false
            v.clipsToBounds = true
            v.alpha = 1               // aperçu du moteur maison : visible pendant le geste
            v.isHidden = true
            addSubview(v)
        }

        // Fond et objets médians (0), encre (10), trait (11), images devant (12), commandes (20).
        host.view.layer.zPosition = 0
        ink.layer.zPosition = 10
        capture.layer.zPosition = 11
        coordinateView.isUserInteractionEnabled = false
        coordinateView.backgroundColor = .clear
        addSubview(coordinateView)
        addSubview(chromeHost.view)
        if useMetal { model.mediaCache.registerMetalSource(source, page: pageID) }
        markerSource.onPresentationChanged = { [weak self] in self?.refreshCompositionVisibility() }
        markerSource.onCompositeFallbackMounted = { [weak self] in
            guard let self, self.markerSource.needsComposite,
                  !self.markerSource.metalAppendPending, !self.markerSource.metalInkExact else { return }
            self.cancelLiveHandoff()
        }

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Sans composition, le rendu PencilKit natif reste le chemin rapide.
    /// Avec des marques, le même host dessine contenu, encre, images et fusion.
    func refreshCompositionVisibility() {
        let composite = markerSource.needsComposite
        if markerSource.metalInkExact { cancelLiveHandoff() }
        let deferred = markerSource.metalAppendPending
        if markerSource.experimentalMetal, !composite, !deferred, !markerSource.metalInkExact,
           !EditorInkEquality.same(ink.drawing, markerSource.committedWriting) {
            ink.drawing = markerSource.committedWriting
            ink.strokeCount = ink.drawing.strokes.count
            if pendingLiveHandoff != nil { ink.setNeedsDisplay() }
        }
        let hideInk = composite && !isPreparingNativeInk
        let alpha: CGFloat = composite ? 0 : 1
        if frontHost.view.isHidden != composite { frontHost.view.isHidden = composite }
        if ink.isHidden != hideInk { ink.isHidden = hideInk }
        let inkAlpha: CGFloat = (markerSource.nativeMetalReady || deferred) ? 0 : alpha
        if ink.alpha != inkAlpha { ink.alpha = inkAlpha }
        if capture.alpha != alpha { capture.alpha = alpha }
    }

    func cancelNativeInkHandoff() {
        guard pendingNativeInk != nil else { return }
        pendingNativeInk = nil
        refreshCompositionVisibility()
    }

    func invalidateNativeHandoff(ifDifferentFrom drawing: PKDrawing) {
        if let pendingNativeInk, !EditorInkEquality.same(pendingNativeInk, drawing) {
            cancelNativeInkHandoff()
        }
    }

    func prepareNativeInkHandoff(_ drawing: PKDrawing) {
        guard markerSource.holdsObjectErasePresentation,
              markerSource.erasure == nil, markerSource.active.isEmpty,
              markerSource.previewRaster == nil,
              model?.inkGestureActive?() != true,
              markerSource.matchesCommittedDrawing(drawing) else { return }
        // Un trait découpé reste dans le rendu à masque explicite, même
        // après retour au stylo : ne pas révéler une représentation native
        // potentiellement différente des fragments.
        if markerSource.committedCount > 0 || markerSource.hasMaskedWriting {
            cancelNativeInkHandoff()
            markerSource.releaseObjectErasePresentation()
            return
        }
        if let pendingNativeInk, EditorInkEquality.same(pendingNativeInk, drawing) { return }
        pendingNativeInk = drawing
        // La toile est préparée derrière la composition, totalement transparente.
        refreshCompositionVisibility()
        ink.drawing = drawing
        ink.strokeCount = drawing.strokes.count
        ink.setNeedsDisplay()
    }

    /// Le rendu natif exact doit être prêt avant de libérer l'aperçu GPU.
    /// Si le reçu tarde, demander un seul redraw de la toile, sans retirer
    /// l'aperçu à une date arbitraire. Le nouveau cache exact peut aussi
    /// acquitter le handoff ; prochain contact/détachement invalident le calque.
    func holdLiveHandoff(_ session: any LiveInkPreviewSession, expected: PKDrawing,
                         directTransfer: Bool = false) -> Bool {
        guard session.ready, window != nil else { return false }
        if markerSource.metalAppendPending {
            if directTransfer, markerSource.beginMetalAppend(expected: expected) {
                liveHandoffs.append(LiveHandoff(id: UUID(), expected: expected, session: session))
                return true
            }
        }
        cancelLiveHandoff()
        let deferred = directTransfer && markerSource.beginMetalAppend(expected: expected)
        guard deferred || !markerSource.needsComposite else { return false }
        let id = UUID()
        liveHandoffs.append(LiveHandoff(id: id, expected: expected, session: session))
        // Un transfert confirmé n'arme aucun timer ni raster de secours.
        if deferred { return true }
        liveHandoffDeadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard let self, self.pendingLiveHandoff?.id == id else { return }
            self.ink.setNeedsDisplay()
        }
        return true
    }

    func cancelLiveHandoff() {
        liveHandoffDeadline?.cancel()
        liveHandoffDeadline = nil
        let previous = liveHandoffs
        liveHandoffs.removeAll()
        if markerSource.metalAppendPending { markerSource.invalidateMetalInk() }
        for item in previous { item.session.stop() }
    }

    func invalidateLiveHandoff(ifDifferentFrom drawing: PKDrawing) {
        if let pendingLiveHandoff, !EditorInkEquality.same(pendingLiveHandoff.expected, drawing) {
            cancelLiveHandoff()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            markerSource.setNativeMetalReady(false)
            cancelLiveHandoff()
        }
    }

    func canvasViewDidFinishRendering(_ canvasView: PKCanvasView) {
        guard canvasView === ink else { return }
        if let pending = pendingLiveHandoff, !markerSource.metalAppendPending,
           EditorInkEquality.same(ink.drawing, pending.expected) {
            // Le delegate peut être appelé pendant l'affectation du dessin,
            // avant la mise à jour du modèle dans CanvasInk.apply.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingLiveHandoff?.id == pending.id,
                      let model = self.model, !self.markerSource.metalAppendPending,
                      EditorInkEquality.same(self.ink.drawing, pending.expected),
                      EditorInkEquality.same(model.inks[self.pageID] ?? PKDrawing(), pending.expected) else { return }
                self.cancelLiveHandoff()
            }
        }
        guard let expected = pendingNativeInk else { return }
        guard let model, model.tool != .eraser, model.inkGestureActive?() != true,
              markerSource.erasure == nil, markerSource.previewRaster == nil,
              markerSource.active.isEmpty,
              markerSource.matchesCommittedDrawing(expected),
              EditorInkEquality.same(ink.drawing, expected),
              EditorInkEquality.same(model.inks[pageID] ?? PKDrawing(), expected) else {
            cancelNativeInkHandoff()
            return
        }
        pendingNativeInk = nil
        markerSource.releaseObjectErasePresentation()
        refreshCompositionVisibility()
    }

    /// Place la page à l'échelle `zoom` : le repère logique a la même transformation
    /// que le contenu, et la toile native conserve sa résolution au zoom.
    func place(frame f: CGRect, pageSize: CGSize, zoom: CGFloat) {
        if coordinateView.bounds.size != pageSize ||
            (coordinateView.transform.a != zoom && !markerSource.metalInkExact) {
            markerSource.setNativeMetalReady(false)
        }
        if pendingLiveHandoff != nil,
           (frame != f || coordinateView.bounds.size != pageSize || coordinateView.transform.a != zoom) {
            cancelLiveHandoff()
        }
        if frame != f {
            frame = f
            layer.shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: f.size)).cgPath
        }
        var hosts: [UIView] = [host.view, frontHost.view, chromeHost.view, coordinateView]
        if let cached = metalInkHost?.view { hosts.append(cached) }
        for view in hosts {
            if view.bounds.size != pageSize || view.transform.a != zoom {
                view.transform = .identity
                view.bounds = CGRect(origin: .zero, size: pageSize)
                view.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            }
            let center = CGPoint(x: f.width / 2, y: f.height / 2)
            if view.center != center { view.center = center }
        }
        // Pendant le pincement, le conteneur entier est transformé : aucune
        // nouvelle génération de tuiles. Ici seulement, à la taille consolidée,
        // remplacer la vue si sa géométrie ou son document change. Une tâche
        // de rendu ancienne ne peut alors plus peindre sur le nouveau calque.
        if isCover, let doc = model?.coverDocument(pageID) {
            pdfDocument = doc
        } else if pdfDocument == nil {
            pdfDocument = model?.pdfDocument(pageID)
        }
        // Couverture : géométrie logique stable, le zoom change seulement la transformation.
        let tileSize = isCover ? pageSize : f.size
        if let doc = pdfDocument, tileSize.width > 0, tileSize.height > 0,
           pdfView?.matches(document: doc, size: tileSize) != true {
            // Le document de dessin reste indépendant et réutilisable entre
            // générations de zoom ; leurs bounds sont toujours immuables.
            let drawing = pdfView.flatMap { $0.document === doc ? $0.tileDrawing : nil }
                ?? model?.pdfTileDrawing(pageID, document: doc)
            if let drawing {
                let next = PDFTileView(frame: CGRect(origin: .zero, size: tileSize), document: doc, drawing: drawing)
                next.layer.zPosition = -1
                let previous = pdfView
                if isCover {
                    // Aperçu de secours généré une seule fois par document logique :
                    // aucun écran blanc lorsque CATiledLayer affine ses tuiles.
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let preview = UIGraphicsImageRenderer(size: tileSize, format: format).image {
                        next.draw(next.layer, in: $0.cgContext)
                    }
                    let fallback = coverFallback ?? UIImageView(frame: bounds)
                    fallback.image = preview
                    fallback.contentMode = .scaleToFill
                    fallback.isUserInteractionEnabled = false
                    fallback.layer.zPosition = -1.5
                    if fallback.superview == nil { addSubview(fallback) }
                    coverFallback = fallback
                    next.backgroundColor = .clear
                    next.isOpaque = false
                }
                addSubview(next)
                pdfView = next
                host.view.backgroundColor = .clear
                previous?.removeFromSuperview()
                next.setNeedsDisplay()
                if !pdfTiles.available { pdfTiles.available = true }
            } else {
                // Ne jamais cacher la page de référence si les octets ne
                // peuvent être ouverts, ni conserver une couverture obsolète.
                pdfView?.removeFromSuperview()
                pdfView = nil
                coverFallback?.removeFromSuperview()
                coverFallback = nil
                if pdfTiles.available { pdfTiles.available = false }
            }
        }
        if let coverFallback, coverFallback.frame != bounds { coverFallback.frame = bounds }
        if isCover, let pdfView {
            let transform = CGAffineTransform(scaleX: zoom, y: zoom)
            if pdfView.transform != transform { pdfView.transform = transform }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            if pdfView.center != center { pdfView.center = center }
        }
        markerSource.setDisplayScale(zoom * (window?.screen.scale ?? 2))
        let content = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
        // Toile d'aperçu du moteur : même géométrie que la toile de la page (zoom natif de PencilKit),
        // pour un aperçu aussi net que le trait final, à tous les zooms.
        if capture.transform != .identity { capture.transform = .identity }
        for v in [ink, capture] {
            if v.frame != bounds { v.frame = bounds }
            if abs(v.zoomScale - zoom) > 0.0001 {
                v.minimumZoomScale = min(zoom, v.zoomScale)
                v.maximumZoomScale = max(zoom, v.zoomScale)
                v.zoomScale = zoom
            }
            if v.minimumZoomScale != zoom { v.minimumZoomScale = zoom }
            if v.maximumZoomScale != zoom { v.maximumZoomScale = zoom }
            if v.contentSize != content { v.contentSize = content }
            if v.contentInset != .zero { v.contentInset = .zero }
            if v.contentOffset != .zero { v.contentOffset = .zero }
        }
    }
}

/// Un seul curseur réutilisé pour le carnet, sans capture des touchers,
