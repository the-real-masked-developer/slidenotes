import SwiftUI
import PencilKit

/// Défilement du carnet (pages SwiftUI + une toile PencilKit par page).
final class NotebookScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Toile d'encre d'une page : ne contient que l'encre de cette page (ajouter un trait reste rapide,
/// même dans un très gros carnet). Elle ne défile pas : le défilement et le zoom sont ceux du carnet.
final class PageInkView: PKCanvasView {
    var pageID = UUID()
    var strokeCount = 0
    /// Couche de capture (stabilisation > 0 %) : PencilKit y enregistre le trait, presque invisible ;
    /// le trait est ensuite lissé puis posé sur la toile de la page.
    var isCapture = false
    /// Surligneurs de la page, affichés séparément sous l'encre manuscrite.
    var marks: [PKStroke] = []
}

/// Page PDF dessinée par tuiles, à la résolution de l'écran pour le zoom actuel : texte et dessins du PDF
/// restent nets à tous les zooms ; seules les parties visibles sont calculées (et gardées en mémoire), une fois.
final class PDFTileView: UIView {
    final class Tiled: CATiledLayer {
        override class func fadeDuration() -> CFTimeInterval { 0.08 }
    }
    override class var layerClass: AnyClass { Tiled.self }
    /// Une génération de tuiles possède une géométrie et un document fixes.
    /// CATiledLayer dessine hors du fil principal : ne jamais relire les
    /// bounds UIKit mutables ni réutiliser ses tuiles après un zoom consolidé.
    let document: CGPDFDocument
    let renderBounds: CGRect

    init(frame: CGRect, document: CGPDFDocument) {
        self.document = document
        self.renderBounds = CGRect(origin: .zero, size: frame.size)
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .white
        isUserInteractionEnabled = false
        clipsToBounds = true
        if let t = layer as? CATiledLayer {
            t.tileSize = CGSize(width: 512, height: 512)
            t.levelsOfDetail = 4
            t.levelsOfDetailBias = 3          // jusqu'à 8× plus fin que l'échelle de base
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func matches(document: CGPDFDocument, size: CGSize) -> Bool {
        self.document === document && renderBounds.size == size
    }

    override func draw(_ layer: CALayer, in ctx: CGContext) {
        let bounds = renderBounds
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(ctx.boundingBoxOfClipPath)
        guard let page = document.page(at: 1), bounds.width > 0, bounds.height > 0 else { return }
        let box = page.getBoxRect(.cropBox)
        let rotated = ((page.rotationAngle % 360) + 360) % 180 != 0
        let w = rotated ? box.height : box.width, h = rotated ? box.width : box.height
        guard w > 0, h > 0 else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.setRenderingIntent(.defaultIntent)
        // Repère PDF (origine en bas à gauche) → repère de la vue.
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: bounds.width / w, y: -bounds.height / h)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h),
                                                 rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }
}

/// Ordre des traits : surligneurs d'abord, puis l'écriture (affichage, gomme et export restent propres).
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
    /// Surligneurs d'abord (dessous), puis l'écriture, chacun dans son ordre.
    static func layered(_ strokes: [PKStroke]) -> [PKStroke] {
        strokes.filter(isHighlight) + strokes.filter { !isHighlight($0) }
    }
}

/// Une page affichée : contenu (SwiftUI) dessous, toile d'encre dessus.
final class PageCell: UIView {
    let host: UIHostingController<EditorPageView>
    let frontHost: UIHostingController<PageFrontImagesView>
    let chromeHost: UIHostingController<PageSelectionChrome>
    let markerSource: PageMarkerSource
    let ink = PageInkView()
    let capture = PageInkView()
    let renderInk = PageInkView()
    let gpenOverlay = UIView()

    /// Page importée d'un PDF : dessinée sous le contenu, en tuiles nettes (voir `PDFTileView`).
    private(set) var pdfView: PDFTileView?
    private var pdfDocument: CGPDFDocument?
    private var coverFallback: UIImageView?

    /// Couverture : redessinée (en vectoriel) quand son titre, sa couleur, son style ou son étiquette changent.
    private weak var model: NotebookEditorModel?
    private let pageID: UUID
    private let isCover: Bool

    init(model: NotebookEditorModel, pageID: UUID) {
        let source = PageMarkerSource()
        markerSource = source
        host = UIHostingController(rootView: EditorPageView(model: model, pageID: pageID, marker: .live(source)))
        frontHost = UIHostingController(rootView: PageFrontImagesView(model: model, pageID: pageID, marker: .live(source)))
        chromeHost = UIHostingController(rootView: PageSelectionChrome(model: model, pageID: pageID))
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

        for v in [capture, renderInk] {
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
        renderInk.layer.zPosition = 10
        renderInk.isUserInteractionEnabled = false
        renderInk.drawingGestureRecognizer.isEnabled = false
        gpenOverlay.isUserInteractionEnabled = false
        gpenOverlay.backgroundColor = .clear
        gpenOverlay.clipsToBounds = true
        gpenOverlay.layer.zPosition = 11
        addSubview(gpenOverlay)
        addSubview(chromeHost.view)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Place la page à l'échelle `zoom` : le contenu SwiftUI est agrandi, l'encre est rendue nativement à cette
    /// échelle (nette à tous les zooms).
    func place(frame f: CGRect, pageSize: CGSize, zoom: CGFloat) {
        if frame != f {
            frame = f
            layer.shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: f.size)).cgPath
        }
        let hosts: [UIView] = [host.view, frontHost.view, chromeHost.view]
        for view in hosts {
            if view.bounds.size != pageSize || view.transform.a != zoom {
                view.transform = .identity
                view.bounds = CGRect(origin: .zero, size: pageSize)
                view.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            }
            view.center = CGPoint(x: f.width / 2, y: f.height / 2)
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
            let next = PDFTileView(frame: CGRect(origin: .zero, size: tileSize), document: doc)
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
        }
        if let coverFallback, coverFallback.frame != bounds { coverFallback.frame = bounds }
        if isCover, let pdfView {
            let transform = CGAffineTransform(scaleX: zoom, y: zoom)
            if pdfView.transform != transform { pdfView.transform = transform }
            pdfView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        if gpenOverlay.frame != bounds { gpenOverlay.frame = bounds }
        let content = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
        // Toile d'aperçu du moteur : même géométrie que la toile de la page (zoom natif de PencilKit),
        // pour un aperçu aussi net que le trait final, à tous les zooms.
        if capture.transform != .identity { capture.transform = .identity }
        for v in [ink, capture, renderInk] {
            if v.frame != bounds { v.frame = bounds }
            if abs(v.zoomScale - zoom) > 0.0001 {
                v.minimumZoomScale = min(zoom, v.zoomScale)
                v.maximumZoomScale = max(zoom, v.zoomScale)
                v.zoomScale = zoom
            }
            if v.minimumZoomScale != zoom { v.minimumZoomScale = zoom }
            if v.maximumZoomScale != zoom { v.maximumZoomScale = zoom }
            if v.contentSize != content { v.contentSize = content }
            if v.contentOffset != .zero { v.contentOffset = .zero }
        }
    }
}

/// Un seul curseur réutilisé pour le carnet, sans capture des touchers,
/// ni mutation du modèle. Disque plein de la teinte active, sans contour.
@MainActor
final class PencilHoverCursorView: UIView {
    private let disk = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
        layer.zPosition = 50
        disk.strokeColor = nil
        disk.lineWidth = 0
        disk.fillColor = UIColor.clear.cgColor
        disk.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
        layer.addSublayer(disk)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(at point: CGPoint, diameter: CGFloat, tint: UIColor) {
        // Ne pas gonfler les mines fines ; seul le diamètre subpixel a un plancher de visibilité.
        let d = max(0.5, diameter)
        let rect = CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)
        let path = UIBezierPath(ovalIn: rect).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disk.path = path
        disk.fillColor = tint.cgColor
        isHidden = false
        CATransaction.commit()
    }
}

/// Carnet : pages à la suite (vers le bas ou sur le côté), une toile d'encre par page visible.
struct NotebookCanvas: UIViewRepresentable {
    let model: NotebookEditorModel
    var topInset: CGFloat
    var blocksInk: Bool = false
    var toolOptionsOpen = false
    var hoverEnabled = true
    var onDismissToolOptions: (() -> Void)?
    var onAddLink: ((UUID, CGPoint) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> NotebookScrollView {
        let c = context.coordinator
        let scroll = NotebookScrollView()
        scroll.backgroundColor = .clear
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.delaysContentTouches = false
        scroll.delegate = c
        scroll.minimumZoomScale = 0.5
        scroll.maximumZoomScale = 5

        let container = UIView()
        container.backgroundColor = .clear
        scroll.addSubview(container)

        let pencil = UIPencilInteraction()
        pencil.delegate = c
        scroll.addInteraction(pencil)

        c.scroll = scroll
        c.blocksInk = blocksInk
        c.toolOptionsOpen = toolOptionsOpen
        c.hoverEnabled = hoverEnabled
        c.onDismissToolOptions = onDismissToolOptions
        c.onAddLink = onAddLink
        c.container = container
        c.defaultPanTypes = scroll.panGestureRecognizer.allowedTouchTypes
        // Tracé stabilisé en temps réel (stabilisation > 0 %) : un seul geste pour tout le carnet,
        // le trait est rendu puis ajouté à la toile de la page touchée.
        scroll.addGestureRecognizer(c.gpen.gesture)
        c.lassoGesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        c.lassoGesture.cancelsTouchesInView = true
        c.lassoGesture.delaysTouchesBegan = false
        c.lassoGesture.delaysTouchesEnded = false
        c.lassoGesture.begin = { [weak c] touch, _ in c?.beginLasso(touch) ?? false }
        c.lassoGesture.move = { [weak c] touch, _ in c?.moveLasso(touch) }
        c.lassoGesture.end = { [weak c] touch, _ in c?.endLasso(touch) }
        c.lassoGesture.cancel = { [weak c] in c?.cancelLasso() }
        c.lassoGesture.isEnabled = false
        scroll.addGestureRecognizer(c.lassoGesture)
        scroll.panGestureRecognizer.require(toFail: c.lassoGesture)
        let hover = UIHoverGestureRecognizer(target: c, action: #selector(Coordinator.pencilHoverChanged(_:)))
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        hover.cancelsTouchesInView = false
        hover.delegate = c
        scroll.addGestureRecognizer(hover)
        c.pencilHover = hover
        c.gpen.beforeBegin = { [weak c] touch in
            c?.hideHover()
            return c?.prepareInkContact(touch) ?? false
        }
        c.gpen.configuration = { [weak c] in c?.gpenConfig() }
        c.gpen.destination = { [weak c] touch in c?.gpenTarget(under: touch) }
        c.gpen.onFinish = { [weak c] stroke, canvas, isShape in c?.finishLive(stroke, on: canvas, isShape: isShape) }
        // Tracé natif : on mesure si le stylet a été maintenu à la fin (formes « tracer puis maintenir »).
        scroll.addGestureRecognizer(c.hold)
        c.hold.cancelsTouchesInView = false
        c.hold.delaysTouchesBegan = false
        c.hold.delaysTouchesEnded = false
        c.hold.delegate = c
        // Toucher une diapo du doigt (sans faire défiler) : sa sélection et ses options réapparaissent.
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.fingerTap(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.cancelsTouchesInView = false
        tap.delegate = c
        scroll.addGestureRecognizer(tap)
        c.fingerTap = tap
        let editMenu = UIEditMenuInteraction(delegate: c)
        scroll.addInteraction(editMenu)
        c.pageMenu = editMenu
        let press = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.pageLongPress(_:)))
        press.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        press.minimumPressDuration = 0.55
        press.allowableMovement = 8
        press.numberOfTouchesRequired = 1
        press.delegate = c
        scroll.addGestureRecognizer(press)
        c.pagePress = press
        // Deux tapes à deux doigts : annuler ; à trois doigts : rétablir (désactivable dans le menu ⋯).
        for (fingers, action) in [(2, #selector(Coordinator.undoTap(_:))), (3, #selector(Coordinator.redoTap(_:)))] {
            let t = UITapGestureRecognizer(target: c, action: action)
            t.numberOfTouchesRequired = fingers
            t.numberOfTapsRequired = 2
            t.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            t.cancelsTouchesInView = false
            t.delaysTouchesEnded = false
            t.delegate = c
            scroll.addGestureRecognizer(t)
        }
        // Repère qu'un Apple Pencil est utilisé (masque ✋ Naviguer), sans rien intercepter.
        let pencilSeen = PencilSeenGesture(onPencil: { [weak c] in c?.pencilDetected() },
                                           onLift: { [weak c] in c?.pencilLifted() })
        pencilSeen.cancelsTouchesInView = false
        pencilSeen.delaysTouchesBegan = false
        pencilSeen.delaysTouchesEnded = false
        pencilSeen.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencilSeen.delegate = c
        scroll.addGestureRecognizer(pencilSeen)
        scroll.onLayout = { [weak c] in c?.layout() }
        // Doigt sur un objet sélectionné : l'objet bouge, le carnet ne défile pas (deux doigts : zoom toujours possible).
        model.onObjectDrag = { [weak scroll] on in scroll?.panGestureRecognizer.isEnabled = !on }
        model.inkGestureActive = { [weak c] in
            guard let c else { return false }
            func active(_ recognizer: UIGestureRecognizer) -> Bool {
                recognizer.state == .began || recognizer.state == .changed
            }
            return active(c.gpen.gesture) || c.cells.values.contains {
                active($0.ink.drawingGestureRecognizer)
            }
        }
        return scroll
    }

    func updateUIView(_ scroll: NotebookScrollView, context: Context) {
        let c = context.coordinator
        c.topInset = topInset
        c.blocksInk = blocksInk
        c.toolOptionsOpen = toolOptionsOpen
        c.hoverEnabled = hoverEnabled
        c.onDismissToolOptions = onDismissToolOptions
        c.onAddLink = onAddLink
        c.applyTool()
        if c.drawingRevision != model.drawingRevision {
            c.drawingRevision = model.drawingRevision
            c.reloadInk()
        }
        if c.layoutRevision != model.layoutRevision {
            c.layoutRevision = model.layoutRevision
            c.pagesChanged()
        }
        if let req = model.scrollRequest, req.token != c.scrollToken {
            c.scrollToken = req.token
            DispatchQueue.main.async { c.scroll(to: req.index) }
        }
        c.layout()
        c.refreshHover()
    }

    /// Délégué des toiles de page : uniquement « le dessin a changé » (le défilement est celui du carnet).
    @MainActor
    final class InkDelegate: NSObject, PKCanvasViewDelegate {
        weak var owner: Coordinator?
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { owner?.inkChanged(canvasView) }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
        let model: NotebookEditorModel
        weak var scroll: NotebookScrollView?
        weak var container: UIView?
        var cells: [UUID: PageCell] = [:]
        let gpen = GPenTEngine()
        let lassoGesture = LassoInputGesture()
        private var lassoOrigin: CGPoint?
        private var pencilInContact = false
        let hold = HoldObserverGesture()
        let inkDelegate = InkDelegate()
        weak var fingerTap: UITapGestureRecognizer?
        weak var pagePress: UILongPressGestureRecognizer?
        weak var pageMenu: UIEditMenuInteraction?
        weak var pencilHover: UIHoverGestureRecognizer?
        private let hoverCursor = PencilHoverCursorView(frame: .zero)
        var hoverEnabled = true
        var menuPage: (UUID, CGPoint)?
        var toolOptionsOpen = false
        var onDismissToolOptions: (() -> Void)?
        var onAddLink: ((UUID, CGPoint) -> Void)?
        var defaultPanTypes: [NSNumber] = []
        var suppress = false
        var drawingRevision: Int
        var layoutRevision: Int
        var scrollToken = 0
        var topInset: CGFloat = 0
        var blocksInk = false
        /// Échelle d'affichage des pages (en dehors d'un pincement en cours).
        private(set) var zoom: CGFloat = 1
        private var minZoom: CGFloat = 0.5
        private var maxZoom: CGFloat = 5
        private var fittedWidth: CGFloat = 0
        private var fittedPage: CGFloat = 0
        private var isLayingOut = false
        private var baking = false
        // Un pincement invalide le tirage jusqu'au prochain glissement volontaire.
        private var pagePullArmed = false

        init(model: NotebookEditorModel) {
            self.model = model
            drawingRevision = model.drawingRevision
            layoutRevision = model.layoutRevision
            super.init()
            inkDelegate.owner = self
        }

        /// Échelle effective (pendant un pincement, le carnet est momentanément agrandi par une transformation).
        private var effectiveZoom: CGFloat { zoom * (scroll?.zoomScale ?? 1) }

        // MARK: Outils

        private var drawMode: Bool { !blocksInk && [.pen, .highlighter, .eraser].contains(model.tool) }
        private var liveMode: Bool { drawMode && model.liveStabilization }

        func applyTool() {
            guard let scroll else { return }
            let draw = drawMode, isLive = liveMode
            let tool = model.pkTool
            let policy: PKCanvasViewDrawingPolicy = model.fingerDrawing && !toolOptionsOpen ? .anyInput : .pencilOnly
            for cell in cells.values { configure(cell, tool: tool, policy: policy, draw: draw, live: isLive) }
            // N.B. : ne jamais réassigner un réglage identique pendant un trait (cela peut interrompre le geste
            // en cours, et le trait disparaît) : chaque réglage n'est écrit que s'il change.
            // Gomme choisie (ou quittée) : surligneurs réunis avec l'écriture pour pouvoir les effacer, ou séparés.
            if marksMerged != shownMerged {
                shownMerged = marksMerged
                reloadInk()
            }
            // Sécurité : sans objet tenu, le défilement est toujours actif.
            if !model.objectDragging && !scroll.panGestureRecognizer.isEnabled { scroll.panGestureRecognizer.isEnabled = true }
            let gpOn = isLive && (model.selection == nil || model.objectMode) && model.captionEdit == nil
            if gpen.gesture.isEnabled != gpOn { gpen.gesture.isEnabled = gpOn }
            if gpOn, model.tool == .pen, let type = model.engineInk?.type {
                gpen.prepareCalibration(type: type)
            }
            let types = (model.fingerDrawing ? [UITouch.TouchType.direct, .pencil] : [UITouch.TouchType.pencil])
                .map { NSNumber(value: $0.rawValue) }
            if gpen.gesture.allowedTouchTypes != types { gpen.gesture.allowedTouchTypes = types }
            // Le stylet ne fait jamais défiler quand il écrit ou sélectionne.
            // Un panneau bloque l'encre mais ne transforme pas le Pencil en doigt.
            let pencilScrolls = !([.pen, .highlighter, .eraser, .lasso].contains(model.tool))
            let panTypes = pencilScrolls ? defaultPanTypes : [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            if scroll.panGestureRecognizer.allowedTouchTypes != panTypes { scroll.panGestureRecognizer.allowedTouchTypes = panTypes }
            // Lasso, ou doigt qui écrit : on défile à deux doigts. Naviguer : un doigt.
            let lassoEnabled = model.tool == .lasso && !blocksInk && !toolOptionsOpen && model.captionEdit == nil
            if lassoGesture.isEnabled != lassoEnabled { lassoGesture.isEnabled = lassoEnabled }
            let lassoTypes = (model.keyboardFingerLasso ? [UITouch.TouchType.direct, .pencil] : [.pencil]).map { NSNumber(value: $0.rawValue) }
            if lassoGesture.allowedTouchTypes != lassoTypes { lassoGesture.allowedTouchTypes = lassoTypes }
            let twoFingers = draw && model.fingerDrawing
            let minTouches = twoFingers ? 2 : 1
            if scroll.panGestureRecognizer.minimumNumberOfTouches != minTouches {
                scroll.panGestureRecognizer.minimumNumberOfTouches = minTouches
            }
        }

        private func configure(_ cell: PageCell, tool: PKTool, policy: PKCanvasViewDrawingPolicy, draw: Bool, live: Bool) {
            let ink = cell.ink, capture = cell.capture
            let chrome = model.tool == .lasso || model.selection?.pageID == ink.pageID
            if cell.chromeHost.view.isUserInteractionEnabled != chrome {
                cell.chromeHost.view.isUserInteractionEnabled = chrome
            }
            // La gomme native reçoit les gestes sur sa toile complète ; le rendu séparé
            // garde le surligneur sous le texte pendant l'effacement.
            let erasing = model.tool == .eraser
            let z: CGFloat = erasing ? -2 : 10
            if ink.layer.zPosition != z { ink.layer.zPosition = z }
            if cell.renderInk.isHidden == erasing { cell.renderInk.isHidden = !erasing }
            // Texte de diapo en cours de modification, ou objet sélectionné (mode objet) : les touchers vont à la page.
            let free = model.captionEdit == nil && model.selection == nil
            if !Self.sameTool(ink.tool, tool) { ink.tool = tool }
            if ink.drawingPolicy != policy { ink.drawingPolicy = policy }
            // Lasso, texte, naviguer : les touchers vont à la page (poignées, mini-barre, texte).
            let native = draw && !live && free
            if ink.isUserInteractionEnabled != native { ink.isUserInteractionEnabled = native }
            if ink.drawingGestureRecognizer.isEnabled != native { ink.drawingGestureRecognizer.isEnabled = native }
            // Moteur maison : la toile d'aperçu (même géométrie que la page) affiche le trait en cours.
            let previewZ: CGFloat = model.tool == .highlighter ? 9.5 : 11
            if capture.layer.zPosition != previewZ { capture.layer.zPosition = previewZ }
            if cell.gpenOverlay.layer.zPosition != previewZ { cell.gpenOverlay.layer.zPosition = previewZ }
            let pencilPreview = draw && live && model.tool == .pen
            if capture.isHidden == pencilPreview { capture.isHidden = !pencilPreview }
            let vectorPreview = draw && live && model.tool == .highlighter
            if cell.gpenOverlay.isHidden == vectorPreview { cell.gpenOverlay.isHidden = !vectorPreview }
            capture.isUserInteractionEnabled = false
            capture.drawingGestureRecognizer.isEnabled = false
        }

        // MARK: Lasso : filtrage au niveau UIKit, jamais une approximation du type de toucher.

        func beginLasso(_ touch: UITouch) -> Bool {
            guard model.tool == .lasso, !blocksInk, !toolOptionsOpen, scroll?.isZooming != true else { return false }
            for (id, cell) in cells {
                let p = touch.location(in: cell)
                guard cell.bounds.contains(p), touch.type == .pencil || (touch.type == .direct && model.fingerLasso(on: id)) else { continue }
                let q = CGPoint(x: p.x / zoom, y: p.y / zoom)
                // Laisser les poignées et les commandes de la sélection courante traiter leurs propres gestes.
                guard model.selection?.pageID != id else { return false }
                lassoOrigin = q
                model.lassoPageID = id
                model.lassoPath = [q]
                return true
            }
            return false
        }

        func moveLasso(_ touch: UITouch) {
            guard let id = model.lassoPageID, let cell = cells[id], let origin = lassoOrigin else { return }
            let p = touch.location(in: cell)
            let q = CGPoint(x: p.x / zoom, y: p.y / zoom)
            if model.lassoShape == .rectangle {
                model.lassoPath = [origin, CGPoint(x: q.x, y: origin.y), q, CGPoint(x: origin.x, y: q.y), origin]
            } else {
                model.lassoPath.append(q)
            }
        }

        func endLasso(_ touch: UITouch) {
            guard let id = model.lassoPageID, let origin = lassoOrigin, let cell = cells[id] else { cancelLasso(); return }
            moveLasso(touch)
            let polygon = model.lassoPath
            let p = touch.location(in: cell)
            let distance = hypot(p.x - origin.x * zoom, p.y - origin.y * zoom)
            cancelLasso()
            if polygon.count > 2, GPenTMath.bounds(polygon).width * zoom > 3 || GPenTMath.bounds(polygon).height * zoom > 3 {
                model.select(polygon: polygon, on: id)
            } else if distance < 3 {
                model.touchPhoto(at: origin, on: id)
            }
        }

        func cancelLasso() {
            lassoOrigin = nil
            model.lassoPageID = nil
            model.lassoPath = []
        }

        // MARK: Survol Apple Pencil

        func hideHover() {
            if !hoverCursor.isHidden { hoverCursor.isHidden = true }
        }

        @objc func pencilHoverChanged(_ recognizer: UIHoverGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed: refreshHover()
            default: hideHover()
            }
        }

        func refreshHover() {
            if #available(iOS 17.5, *), !UIPencilInteraction.prefersHoverToolPreview {
                hideHover()
                return
            }
            guard hoverEnabled, !pencilInContact, drawMode, !toolOptionsOpen, model.selection == nil, model.captionEdit == nil,
                  let hover = pencilHover, hover.state == .began || hover.state == .changed,
                  let scroll, !scroll.isZooming, !scroll.isDragging, !scroll.isDecelerating,
                  gpen.gesture.state != .began, gpen.gesture.state != .changed,
                  !cells.values.contains(where: {
                      $0.ink.drawingGestureRecognizer.state == .began ||
                      $0.ink.drawingGestureRecognizer.state == .changed
                  }) else { hideHover(); return }
            let viewportPoint = hover.location(in: scroll)
            guard scroll.bounds.contains(viewportPoint),
                  viewportPoint.y - scroll.bounds.minY >= topInset else { hideHover(); return }
            guard let cell = cells.values.first(where: { $0.bounds.contains(hover.location(in: $0)) }) else {
                hideHover(); return
            }
            let width: CGFloat
            let tint: UIColor
            switch model.tool {
            case .pen:
                tint = UIColor(Color(hex: model.penColors[model.penColorIndex]))
                // Pour la plume et le pinceau, il s'agit de la mine nominale :
                // pression et direction de contact ne sont pas encore connues.
                if !liveMode, let tool = model.pkTool as? PKInkingTool {
                    width = tool.width * InkCalibration.ratio(tool.inkType)
                } else {
                    let nominal = model.activePenWidths[model.penWidthIndex]
                    let nib: GPenTMath.Nib = model.penStyle == .ballpoint ? .ball : (model.penStyle == .fountain ? .fountain : .brush)
                    width = GPenTMath.hoverWidth(nib, nominal: nominal,
                                                 azimuth: hover.azimuthAngle(in: cell), altitude: hover.altitudeAngle,
                                                 pressureEnabled: NotebookEditorModel.pressureOn, tiltEnabled: NotebookEditorModel.tiltOn)
                }
            case .highlighter:
                width = model.highlighterWidths[model.highlighterWidthIndex]
                // La couleur est celle de la mine ; seul l'aperçu a un
                // minimum d'opacité pour rester visible avant contact.
                tint = UIColor(Color(hex: model.highlighterColors[model.highlighterColorIndex]))
                    .withAlphaComponent(max(0.35, CGFloat(model.highlighterOpacity)))
            case .eraser:
                // La gomme objet efface un trait entier, pas une surface.
                // Son cercle est un repère de position ; la gomme bitmap
                // indique le diamètre paramétré.
                width = model.eraserPartial ? ((model.pkTool as? PKEraserTool)?.width ?? model.eraserWidths[model.eraserWidthIndex]) : 6 / max(zoom, 0.01)
                tint = UIColor.systemGray.withAlphaComponent(0.55)
            default: hideHover(); return
            }
            guard let diameter = GPenTMath.hoverDiameter(width: width, zoom: zoom) else {
                hideHover(); return
            }
            if hoverCursor.superview !== cell {
                hoverCursor.removeFromSuperview()
                cell.addSubview(hoverCursor)
            }
            if hoverCursor.frame != cell.bounds { hoverCursor.frame = cell.bounds }
            hoverCursor.display(at: hover.location(in: cell), diameter: diameter, tint: tint)
        }

        // MARK: Encre

        func reloadInk() {
            for cell in cells.values { setInk(cell.ink) }
        }

        private func setInk(_ ink: PageInkView) {
            show(model.inks[ink.pageID] ?? PKDrawing(), on: ink)
        }

        /// Gomme : surligneurs et écriture réunis dans la toile modifiable (la gomme efface les deux).
        private var marksMerged: Bool { model.tool == .eraser }
        private var shownMerged = false

        /// Rendu de l'encre : le même marqueur est composé sur le fond et les images,
        /// jamais en un rectangle au-dessus des glyphes.
        private func show(_ d: PKDrawing, on ink: PageInkView) {
            let cell = cells[ink.pageID]
            let merged = marksMerged
            let highlights = d.strokes.filter(InkOrder.isHighlight)
            let writing = PKDrawing(strokes: d.strokes.filter { !InkOrder.isHighlight($0) })
            let shown = merged ? d : writing
            if !Self.sameInk(ink.drawing, shown) {
                suppress = true
                ink.drawing = shown
                suppress = false
            }
            ink.marks = merged ? [] : highlights
            ink.strokeCount = ink.drawing.strokes.count
            guard let cell else { return }
            cell.markerSource.setCommitted(highlights)
            if merged {
                if !Self.sameInk(cell.renderInk.drawing, writing) { cell.renderInk.drawing = writing }
            } else if !cell.renderInk.drawing.strokes.isEmpty {
                cell.renderInk.drawing = PKDrawing()
            }
        }

        /// Même outil (type, couleur, épaisseur) : inutile de le réassigner.
        static func sameTool(_ a: PKTool, _ b: PKTool) -> Bool {
            switch (a, b) {
            case let (x as PKInkingTool, y as PKInkingTool):
                return x.inkType == y.inkType && x.width == y.width && x.color == y.color
            case let (x as PKEraserTool, y as PKEraserTool):
                return x.eraserType == y.eraserType && x.width == y.width
            case (is PKLassoTool, is PKLassoTool):
                return true
            default:
                return false
            }
        }

        /// Même encre (mêmes traits, mêmes emplacements) : comparaison rapide.
        static func sameInk(_ a: PKDrawing, _ b: PKDrawing) -> Bool {
            guard a.strokes.count == b.strokes.count else { return false }
            for (x, y) in zip(a.strokes, b.strokes) {
                guard x.renderBounds == y.renderBounds, x.path.count == y.path.count, x.ink.inkType == y.ink.inkType,
                      x.ink.color == y.ink.color, x.transform == y.transform else { return false }
                if x.mask != nil || y.mask != nil {
                    guard PKDrawing(strokes: [x]).dataRepresentation() == PKDrawing(strokes: [y]).dataRepresentation() else { return false }
                }
            }
            return true
        }

        /// Papier sombre (Nuit) : pas de mode « produit » (le surligneur y deviendrait invisible).
        func darkPaper(_ page: UUID) -> Bool {
            guard let slide = model.slide(page) else { return false }
            return PaperSpec.of(slide, in: model.document).tone.isDark
        }

        /// Toile modifiable → encre complète de la page (surligneurs mis de côté remis dessous).
        private func full(_ d: PKDrawing, _ ink: PageInkView) -> PKDrawing {
            ink.marks.isEmpty ? d : PKDrawing(strokes: ink.marks + d.strokes)
        }

        func inkView(under touch: UITouch) -> PKCanvasView? {
            for cell in cells.values where cell.bounds.contains(touch.location(in: cell)) { return cell.ink }
            return nil
        }

        /// Partie visible de la toile d'une page (l'aperçu du trait se limite à l'écran).
        func visibleRect(in canvas: PKCanvasView) -> CGRect {
            guard let scroll else { return canvas.bounds }
            return scroll.convert(scroll.bounds, to: canvas).intersection(canvas.bounds)
        }

        /// Ne pas désactiver le recognizer pendant la transition objet → encre.
        /// Le même geste Pencil peut ainsi commencer sur la toile qu'il vient de libérer.
        func prepareInkContact(_ touch: UITouch) -> Bool {
            guard !blocksInk, cells.values.contains(where: { $0.bounds.contains(touch.location(in: $0)) }) else { return false }
            if toolOptionsOpen {
                toolOptionsOpen = false
                onDismissToolOptions?()
                if touch.type != .pencil { return false }
            }
            if model.objectMode {
                guard touch.type == .pencil else { return false }
                model.dismissSelection()
            }
            return model.selection == nil && model.captionEdit == nil
        }

        func gpenConfig() -> GPenTEngine.Configuration? {
            guard let ink = model.engineInk else { return nil }
            let nib: GPenTMath.Nib
            switch (model.tool, model.penStyle) {
            case (.highlighter, _): nib = .marker
            case (_, .ballpoint): nib = .ball
            case (_, .fountain): nib = .fountain
            case (_, .brush): nib = .brush
            }
            return .init(inkType: ink.type, nib: nib, color: ink.color, width: ink.width,
                         smoothing: CGFloat(model.engineSmoothing), straight: model.engineStraight,
                         shapes: model.shapeSnap, pressure: NotebookEditorModel.pressureOn,
                         tilt: NotebookEditorModel.tiltOn)
        }

        func gpenTarget(under touch: UITouch) -> GPenTEngine.Destination? {
            guard scroll?.isZooming != true else { return nil }
            for cell in cells.values where cell.bounds.contains(touch.location(in: cell)) {
                return .init(ink: cell.ink, overlay: cell.gpenOverlay, preview: cell.capture,
                             zoom: max(zoom, 0.01), markerSource: cell.markerSource)
            }
            return nil
        }

        /// Trait du moteur maison terminé : gribouillage = effacer, pointillés, puis ajout à la page (un seul « annuler »).
        func finishLive(_ stroke: PKStroke, on canvas: PKCanvasView, isShape: Bool = false) {
            guard let ink = canvas as? PageInkView else { return }
            let current = model.inks[ink.pageID] ?? ink.drawing
            if !isShape, model.tool == .pen, let erased = Scribble.erase(with: stroke, in: current) {
                apply(erased, to: ink)                       // gribouiller sur un trait l'efface
                model.toast = "Effacé par gribouillage · « Annuler » pour revenir"
                return
            }
            var strokes = [stroke]
            if model.dashed, model.tool == .pen { strokes = DashMaker.dashes(from: strokes[0]) }
            // Forme « enregistrée » du trait (PencilKit compresse les points) : identique en mémoire et sur le disque,
            // la fusion avec l'autre appareil le reconnaît toujours.
            if let data = try? PKDrawing(data: PKDrawing(strokes: strokes).dataRepresentation()) { strokes = data.strokes }
            var d = current                                       // le modèle fait foi
            if model.tool == .highlighter {
                // Surligneurs rangés avant l'écriture (affichés à part, en « produit », au-dessus d'elle).
                d.strokes = InkOrder.layered(d.strokes + strokes)
            } else {
                d.strokes.append(contentsOf: strokes)
            }
            apply(d, to: ink)
        }

        /// Nouvelle encre complète de la page : affichée (écriture / surligneurs) et enregistrée.
        private func apply(_ d: PKDrawing, to ink: PageInkView) {
            show(d, on: ink)
            model.drawingChanged(d, page: ink.pageID)
        }

        func inkChanged(_ canvasView: PKCanvasView) {
            guard !suppress, let ink = canvasView as? PageInkView else { return }
            if ink.isCapture { return }
            hideHover()
            var d = ink.drawing
            // Tracé natif : gribouillage = effacer, formes (maintien mesuré pendant le geste) et pointillés.
            if d.strokes.count == ink.strokeCount + 1, ink.tool is PKInkingTool, let last = d.strokes.last {
                var before = d
                before.strokes.removeLast()
                if model.tool == .pen, let erased = Scribble.erase(with: last, in: full(before, ink)) {
                    apply(erased, to: ink)
                    model.toast = "Effacé par gribouillage · « Annuler » pour revenir"
                    return
                }
                var replacement: [PKStroke]?
                if model.shapeSnap, let shape = ShapeSnapper.snap(last, held: hold.heldAtEnd ? true : nil) {
                    replacement = [shape]
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if model.dashed, model.tool == .pen {
                    replacement = DashMaker.dashes(from: replacement?.first ?? last)
                }
                if let replacement {
                    d.strokes.removeLast()
                    d.strokes.append(contentsOf: replacement)
                    suppress = true
                    ink.drawing = d
                    suppress = false
                }
            }
            ink.strokeCount = d.strokes.count
            let complete = full(d, ink)
            if model.tool == .highlighter && !marksMerged {
                apply(PKDrawing(strokes: InkOrder.layered(complete.strokes)), to: ink)
            } else {
                if marksMerged { show(complete, on: ink) }
                model.drawingChanged(complete, page: ink.pageID)
            }
        }

        // MARK: Mise en page

        func layout() {
            guard !isLayingOut, !baking, let scroll, let container else { return }
            isLayingOut = true
            defer { isLayingOut = false }
            let w = scroll.bounds.width
            guard w > 0 else { return }

            let widest = max(model.widths.max() ?? PageMetrics.width, PageMetrics.width)
            if abs(w - fittedWidth) > 1 || widest != fittedPage {
                fittedWidth = w
                fittedPage = widest
                let margin: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 48 : 16
                let fit = (w - margin) / widest
                minZoom = fit * 0.22                     // pincer pour voir plusieurs pages d'un coup
                maxZoom = fit * 5
                if scroll.zoomScale != 1 { scroll.zoomScale = 1 }
                zoom = fit
                scroll.minimumZoomScale = minZoom / zoom
                scroll.maximumZoomScale = maxZoom / zoom
            }
            if abs(model.viewZoom - zoom) > 0.001 { DispatchQueue.main.async { [model, zoom] in model.viewZoom = zoom } }
            let pinching = abs(scroll.zoomScale - 1) > 0.0001
            if !pinching {
                let size = CGSize(width: model.totalSize.width * zoom, height: model.totalSize.height * zoom)
                if container.transform != .identity { container.transform = .identity }
                if container.frame != CGRect(origin: .zero, size: size) { container.frame = CGRect(origin: .zero, size: size) }
                if scroll.contentSize != size { scroll.contentSize = size }
                scroll.alwaysBounceHorizontal = model.layoutHorizontal
                scroll.alwaysBounceVertical = !model.layoutHorizontal
            }
            centerContent()
            updateVisiblePages(placeCells: !pinching)
        }

        /// Pages plus étroites que l'écran : toujours centrées (aussi pendant le pincement).
        private func centerContent() {
            guard let scroll else { return }
            let w = scroll.bounds.width
            let contentW = scroll.contentSize.width
            let insetX = model.layoutHorizontal ? 12 : max((w - contentW) / 2, 0)
            let inset = UIEdgeInsets(top: topInset, left: insetX, bottom: scroll.safeAreaInsets.bottom + 90, right: insetX)
            if scroll.contentInset != inset {
                scroll.contentInset = inset
                if !model.layoutHorizontal && contentW <= w { scroll.contentOffset.x = -insetX }
            }
        }

        func pagesChanged() {
            for (id, cell) in cells where !model.pageIDs.contains(id) {
                cell.removeFromSuperview()
                cells[id] = nil
            }
            for cell in cells.values { setInk(cell.ink) }
            layout()
        }

        private func updateVisiblePages(placeCells: Bool) {
            guard let scroll, let container else { return }
            let z = max(effectiveZoom, 0.01)
            let visibleRect = CGRect(x: scroll.contentOffset.x / z, y: scroll.contentOffset.y / z,
                                     width: scroll.bounds.width / z, height: scroll.bounds.height / z).insetBy(dx: -400, dy: -400)
            var visible = Set<UUID>()
            let tool = model.pkTool
            let policy: PKCanvasViewDrawingPolicy = model.fingerDrawing ? .anyInput : .pencilOnly
            for (i, id) in model.pageIDs.enumerated() {
                guard let frame = model.pageFrame(i), frame.intersects(visibleRect)
                    || (model.tool == .text && (model.activeRichPage == id || model.richFocus?.page == id)) else { continue }
                visible.insert(id)
                let cell: PageCell
                if let existing = cells[id] {
                    cell = existing
                } else {
                    cell = PageCell(model: model, pageID: id)
                    cell.ink.delegate = inkDelegate
                    cell.capture.delegate = inkDelegate
                    configure(cell, tool: tool, policy: policy, draw: drawMode, live: liveMode)
                    container.addSubview(cell)
                    cells[id] = cell
                    cell.place(frame: scaled(frame), pageSize: frame.size, zoom: zoom)
                    setInk(cell.ink)
                }
                if placeCells { cell.place(frame: scaled(frame), pageSize: frame.size, zoom: zoom) }
            }
            for (id, cell) in cells where !visible.contains(id) {
                cell.removeFromSuperview()
                cells[id] = nil
                model.releaseImages(for: id)
            }
            let center = CGPoint(x: (scroll.contentOffset.x + scroll.bounds.width / 2) / z,
                                 y: (scroll.contentOffset.y + scroll.bounds.height / 2) / z)
            DispatchQueue.main.async { [model] in model.updateCurrentPage(center: center) }
        }

        private func scaled(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX * zoom, y: r.minY * zoom, width: r.width * zoom, height: r.height * zoom)
        }

        func scroll(to index: Int) {
            guard let scroll, model.pageIDs.indices.contains(index), let frame = model.pageFrame(index) else { return }
            let z = effectiveZoom
            let animated = !(model.tool == .text && model.richFocus?.page == model.pageIDs[index])
            if model.layoutHorizontal {
                let x = frame.minX * z - scroll.contentInset.left
                let maxX = max(scroll.contentSize.width - scroll.bounds.width + scroll.contentInset.right, -scroll.contentInset.left)
                scroll.setContentOffset(CGPoint(x: min(max(x, -scroll.contentInset.left), maxX), y: -scroll.contentInset.top),
                                        animated: animated)
            } else {
                let y = frame.minY * z - scroll.contentInset.top + 8
                let maxY = max(scroll.contentSize.height - scroll.bounds.height + scroll.contentInset.bottom, -scroll.contentInset.top)
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(max(y, -scroll.contentInset.top), maxY)), animated: animated)
            }
        }

        // MARK: Zoom (pincement fluide, puis rendu net à la nouvelle échelle)

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            pagePullArmed = false
            model.pullProgress = 0
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            pagePullArmed = false
            hideHover()
            layout()
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            guard let scroll, abs(scale - 1) > 0.0001 else { return }
            let offset = scroll.contentOffset
            baking = true
            UIView.performWithoutAnimation {
                zoom = min(max(zoom * scale, minZoom), maxZoom)
                scroll.zoomScale = 1
                scroll.minimumZoomScale = minZoom / zoom
                scroll.maximumZoomScale = maxZoom / zoom
                container?.transform = .identity
            }
            baking = false
            layout()
            let w = scroll.bounds.width
            let centeredX = scroll.contentSize.width <= w ? -scroll.contentInset.left : offset.x
            scroll.contentOffset = CGPoint(x: centeredX, y: offset.y)
            layout()
        }

        // MARK: Tirer au-delà de la dernière page → nouvelle page

        private static let pullDistance: CGFloat = 110

        /// Distance tirée au-delà de la fin du carnet (vers le bas, ou vers la droite en défilement horizontal).
        private func overscroll(_ s: UIScrollView) -> CGFloat {
            let i = s.adjustedContentInset
            if model.layoutHorizontal {
                return PagePullMath.overscroll(offset: s.contentOffset.x, viewport: s.bounds.width,
                                               content: s.contentSize.width, leading: i.left, trailing: i.right)
            }
            return PagePullMath.overscroll(offset: s.contentOffset.y, viewport: s.bounds.height,
                                           content: s.contentSize.height, leading: i.top, trailing: i.bottom)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            pagePullArmed = !baking && !scrollView.isZooming && !scrollView.isZoomBouncing
                && scrollView.pinchGestureRecognizer?.state != .began
                && scrollView.pinchGestureRecognizer?.state != .changed
            model.pullProgress = 0
        }

        private func pagePullProgress(_ s: UIScrollView) -> CGFloat {
            let pinch = s.pinchGestureRecognizer?.state
            let blocked = baking || s.isZooming || s.isZoomBouncing || pinch == .began || pinch == .changed
            if blocked { pagePullArmed = false }
            let translation = s.panGestureRecognizer.translation(in: s)
            let forward = model.layoutHorizontal ? -translation.x : -translation.y
            let cross = model.layoutHorizontal ? translation.y : translation.x
            return PagePullMath.progress(armed: pagePullArmed && !blocked,
                                         overscroll: overscroll(s), forward: forward,
                                         cross: cross, threshold: Self.pullDistance)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            hideHover()
            // UIScrollView peut appeler son délégué synchroniquement lors
            // du retour à zoomScale = 1. Ne pas replacer les pages au milieu
            // de la transaction de consolidation.
            guard !baking else { return }
            updateVisiblePages(placeCells: abs(scrollView.zoomScale - 1) < 0.0001)
            let p = scrollView.isDragging ? pagePullProgress(scrollView) : 0
            if abs(p - model.pullProgress) > 0.02 || (p == 0) != (model.pullProgress == 0) {
                if p >= 1 && model.pullProgress < 1 { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                model.pullProgress = p
            }
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let add = pagePullProgress(scrollView) >= 1 && !model.pageIDs.isEmpty
            pagePullArmed = false
            model.pullProgress = 0
            if add {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let scroll = self.scroll, !scroll.isZooming, !scroll.isZoomBouncing else { return }
                    self.model.addPageAtEnd()
                }
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            pagePullArmed = false
            model.pullProgress = 0
        }

        // MARK: Toucher une diapo au doigt

        /// Actif quand le doigt n'écrit pas (stylo au Pencil) et en mode Naviguer.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g === pagePress {
                // Ne pas voler les appuis longs de sélection de texte ou les objets.
                guard !blocksInk, !toolOptionsOpen, model.selection == nil, model.captionEdit == nil,
                      model.tool != .lasso,
                      !model.fingerDrawing || !drawMode || liveMode else { return false }
                for (id, cell) in cells {
                    let p = g.location(in: cell)
                    if cell.bounds.contains(p) {
                        let q = CGPoint(x: p.x / zoom, y: p.y / zoom)
                        return !model.hasObject(at: q, on: id)
                    }
                }
                return false
            }
            guard g === fingerTap else { return true }
            return toolOptionsOpen || (model.selection != nil && model.objectMode)
                || ((drawMode && !model.fingerDrawing) || model.tool == .hand)
                || (model.tool == .text && model.currentIsKeyboard)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            g === fingerTap || g === pagePress && other === gpen.gesture
                || g === pencilHover || other === pencilHover
                || g is PencilSeenGesture || g is HoldObserverGesture
                || ((g as? UITapGestureRecognizer)?.numberOfTouchesRequired ?? 1) > 1
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g === pagePress {
                var view = touch.view
                while let v = view {
                    if v is UITextView || v is UITextField || v is UIControl { return false }
                    view = v.superview
                }
            }
            return true
        }

        @objc func pageLongPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let scroll else { return }
            for (id, cell) in cells {
                let p = g.location(in: cell)
                guard cell.bounds.contains(p) else { continue }
                gpen.gesture.cancelFingerGesture()
                menuPage = (id, CGPoint(x: p.x / zoom, y: p.y / zoom))
                pageMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: g.location(in: scroll)))
                return
            }
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let (page, point) = menuPage else { return nil }
            return UIMenu(children: [
                UIAction(title: "Coller", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                    self?.model.paste(on: page, at: point)
                },
                UIAction(title: "Ajouter un lien", image: UIImage(systemName: "link")) { [weak self] _ in
                    self?.onAddLink?(page, point)
                }
            ])
        }

        @objc func undoTap(_ g: UITapGestureRecognizer) {
            guard g.state == .ended, model.tapUndo else { return }
            if model.canUndo { model.undo(); model.toast = "↶ Annulé" } else { model.toast = "Rien à annuler" }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        @objc func redoTap(_ g: UITapGestureRecognizer) {
            guard g.state == .ended, model.tapUndo else { return }
            if model.canRedo { model.redo(); model.toast = "↷ Rétabli" } else { model.toast = "Rien à rétablir" }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        @objc func fingerTap(_ g: UITapGestureRecognizer) {
            guard g.state == .ended else { return }
            if toolOptionsOpen {
                toolOptionsOpen = false
                onDismissToolOptions?()
                return
            }
            for (id, cell) in cells {
                let p = g.location(in: cell)
                guard cell.bounds.contains(p) else { continue }
                if let selection = model.selection, model.objectMode {
                    if selection.pageID != id { model.dismissSelection() }
                    return
                }
                let pagePoint = CGPoint(x: p.x / zoom, y: p.y / zoom)
                if model.tool == .text && model.slide(id)?.isKeyboard == true {
                    if model.hasPhotoOrImage(at: pagePoint, on: id)
                        || (model.textBoxes[id] ?? []).contains(where: {
                            NotebookEditorModel.frame(of: $0, pageHeight: model.slide(id)?.pageMinHeight ?? PageMetrics.minHeight).contains(pagePoint)
                        }) {
                        model.activeTextView?.resignFirstResponder()
                        model.touchPhoto(at: pagePoint, on: id)
                    }
                } else {
                    model.touchPhoto(at: pagePoint, on: id)
                }
                return
            }
        }

        // MARK: Apple Pencil (double-tap)

        func pencilLifted() { pencilInContact = false }

        func pencilDetected() {
            pencilInContact = true
            hideHover()
            if !model.pencilSeen { model.pencilSeen = true }
            // Les outils natifs ne passent pas par prepareInkContact.
            if !liveMode, !blocksInk, [.pen, .highlighter, .eraser].contains(model.tool) {
                if toolOptionsOpen { toolOptionsOpen = false; onDismissToolOptions?() }
                if model.objectMode { model.dismissSelection(); applyTool() }
            }
        }

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            switch UIPencilInteraction.preferredTapAction {
            case .switchEraser: model.toggleEraser()
            case .switchPrevious: model.switchToPrevious()
            default: break
            }
        }
    }
}

/// Une page dans le carnet : contenu + zones de texte.
struct EditorPageView: View {
    let model: NotebookEditorModel
    let pageID: UUID
    var marker: PageMarkerPresentation? = nil

    private var isKeyboard: Bool { model.slide(pageID)?.isKeyboard ?? false }
    private var typing: Bool { isKeyboard && model.tool == .text }

    private var pageContent: PageContent {
        var c = model.content(for: pageID)
        if typing {
            c.richText = nil                    // la zone d'écriture prend le relais
            c.images = c.images.filter { $0.plane == 0 }; c.photos = [] // les objets médians sont dessinés au-dessus du UITextView
        }
        if model.tool == .text { c.editingTables = true }   // tableaux modifiables sur toutes les pages
        c.hiddenCaption = model.captionEdit?.photo   // texte de diapo en cours de modification sur place
        c.pdfDrawnBelow = true                        // à l'écran, la page PDF est dessinée en tuiles nettes sous le contenu
        c.coverDrawnBelow = model.coverDocument(pageID) != nil   // la couverture aussi (titre net à tous les zooms)
        return c
    }

    var body: some View {
        let size = RichText.textSize(pageWidth: model.slide(pageID)?.pageWidth ?? PageMetrics.width,
                                     pageHeight: model.slide(pageID)?.pageMinHeight ?? PageMetrics.minHeight,
                                     pageMargin: model.pageMargin(pageID))
        PageContentView(content: pageContent,
                        textBoxes: (model.tool == .text || typing) ? [] : (model.textBoxes[pageID] ?? []),
                        marker: marker, includeForegroundImages: false,
                        lectureFilledSlots: typing ? Set((model.pagePhotos[pageID] ?? model.slide(pageID)?.photos ?? []).compactMap(\.slot)) : nil)
            .overlay {
                // Repères de marges (transparents) pendant le réglage.
                if typing, model.marginPageID == pageID, let indent = model.marginGuide {
                    GeometryReader { g in
                        let m = PageMetrics.margin
                        let left = m + indent, right = g.size.width - m - indent
                        ZStack(alignment: .topLeading) {
                            Rectangle().fill(Theme.lavender.opacity(0.25)).frame(width: left)
                            Rectangle().fill(Theme.lavender.opacity(0.25)).frame(width: max(g.size.width - right, 0))
                                .offset(x: right)
                            Path { p in
                                p.move(to: CGPoint(x: left, y: 0)); p.addLine(to: CGPoint(x: left, y: g.size.height))
                                p.move(to: CGPoint(x: right, y: 0)); p.addLine(to: CGPoint(x: right, y: g.size.height))
                            }
                            .stroke(Theme.ink.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [6, 4]))
                        }
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(Motion.snappy, value: model.marginGuide != nil)
            .overlay(alignment: .topLeading) {
                if typing {
                    RichTextEditor(model: model, pageID: pageID)
                        .frame(width: size.width, height: size.height)
                        .padding(.horizontal, PageMetrics.margin + model.pageMargin(pageID))
                        .padding(.vertical, PageMetrics.margin)
                }
            }
            .overlay(alignment: .topLeading) {
                if typing {
                    var c = model.content(for: pageID)
                    let _ = { c.editingTables = true; c.hiddenCaption = model.captionEdit?.photo }()
                    PageObjectsLayer(content: c, boxes: model.textBoxes[pageID] ?? [], marker: marker, plane: 1)
                }
            }
            .overlay(alignment: .topLeading) {
                // Texte reconnu modifié sur place (toucher le texte d'une diapo).
                if let edit = model.captionEdit, edit.page == pageID, let photo = model.photo(edit.photo) {
                    let top = photo.origin.y + photo.imageHeight + photo.spacing
                    InlineCaptionEditor(model: model, photoID: photo.id,
                                        tapPoint: CGPoint(x: edit.point.x - photo.origin.x, y: edit.point.y - top),
                                        fontSize: photo.fontSize)
                        .frame(width: photo.width)
                        .offset(x: photo.origin.x, y: top)
                        .id(edit.photo)
                }
            }
            .overlay {
                if model.tool == .text && !isKeyboard {
                TextBoxesLayer(boxes: model.boxesBinding(pageID),
                               selectedID: Binding(get: { model.selectedBoxID }, set: { model.selectedBoxID = $0 }),
                               focusID: Binding(get: { model.focusBoxID }, set: { model.focusBoxID = $0 }),
                               interactive: model.tool == .text && !isKeyboard,
                               onAdd: { model.addBox(on: pageID, at: $0) },
                               onFinish: { model.finishBox($0, on: pageID) },
                               onDelete: { model.deleteBox($0, on: pageID) },
                               onCommit: { model.commit() },
                               pageHeight: model.slide(pageID)?.pageMinHeight ?? PageMetrics.minHeight,
                               handleScale: 1 / max(model.viewZoom, 0.05))
                    .allowsHitTesting(model.selection?.pageID != pageID)
                }
            }
            .overlay(alignment: .topLeading) {
                // Tableaux modifiables (au-dessus des zones de texte : toucher une case écrit dans la case).
                if model.tool == .text && model.selection?.pageID != pageID {
                    TableEditorLayer(model: model, pageID: pageID)
                }
            }
            .coordinateSpace(name: "tablepage")
    }
}


/// Les images au premier plan masquent même l'encre, selon leur alpha réel.
struct PageFrontImagesView: View {
    let model: NotebookEditorModel
    let pageID: UUID
    let marker: PageMarkerPresentation
    var body: some View {
        let c = model.content(for: pageID)
        PageObjectsLayer(content: c, marker: marker, plane: 2)
            .allowsHitTesting(false)
    }
}

/// Les poignées et commandes ne sont pas un objet : elles restent au-dessus
/// de tous les plans, y compris le UITextView et les images au premier plan.
struct PageSelectionChrome: View {
    let model: NotebookEditorModel
    let pageID: UUID
    var body: some View {
        if model.tool == .lasso || model.selection?.pageID == pageID {
            SelectionLayer(model: model, pageID: pageID)
        } else {
            Color.clear.allowsHitTesting(false)
        }
    }
}
