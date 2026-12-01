import SwiftUI
import PencilKit

final class NotebookCanvasView: PKCanvasView {
    var onLayout: (() -> Void)?
    weak var pagesContainer: UIView?
    /// Lasso, texte, naviguer : les touchers vont aux pages (poignées, mini-barre, texte) et non à la couche d'encre,
    /// qui est posée au-dessus d'elles. Le défilement à deux doigts et le zoom restent gérés par la toile.
    var routesTouchesToPages = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if routesTouchesToPages, let container = pagesContainer {
            let p = convert(point, to: container)
            if let v = container.hitTest(p, with: event), v !== container { return v }
        }
        return super.hitTest(point, with: event)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Toile unique pour tout le carnet : défilement vertical continu, zoom net (rendu natif PencilKit).
/// Les pages (SwiftUI) sont dessous ; seules les pages visibles sont chargées.
struct NotebookCanvas: UIViewRepresentable {
    let model: NotebookEditorModel
    var topInset: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> NotebookCanvasView {
        let c = context.coordinator
        let canvas = NotebookCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light          // couleurs d'encre exactes sur papier blanc
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.alwaysBounceVertical = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.drawing = model.drawing
        canvas.delegate = c

        let container = UIView()
        container.backgroundColor = .clear
        canvas.addSubview(container)
        canvas.sendSubviewToBack(container)

        let pencil = UIPencilInteraction()
        pencil.delegate = c
        canvas.addInteraction(pencil)

        c.canvas = canvas
        c.container = container
        canvas.pagesContainer = container
        // Tracé stabilisé en temps réel (stabilisation > 0 %).
        c.live.canvas = canvas
        canvas.addGestureRecognizer(c.live.gesture)
        c.defaultPanTypes = canvas.panGestureRecognizer.allowedTouchTypes
        c.live.config = { [weak c] in c?.liveConfig() }
        c.live.onFinish = { [weak c] stroke in c?.finishLive(stroke) }
        c.strokeCount = model.drawing.strokes.count
        canvas.onLayout = { [weak c] in c?.layout() }
        return canvas
    }

    func updateUIView(_ canvas: NotebookCanvasView, context: Context) {
        let c = context.coordinator
        c.topInset = topInset
        canvas.tool = model.pkTool
        canvas.drawingPolicy = model.fingerDrawing ? .anyInput : .pencilOnly
        let textMode = model.tool == .text
        let lassoMode = model.tool == .lasso       // notre lasso (avec redimensionnement), pas celui de PencilKit
        let handMode = model.tool == .hand         // naviguer : un doigt fait défiler, rien n'est dessiné
        // Stabilisation > 0 % : notre capture (lissée en direct) remplace le tracé de PencilKit.
        // À 0 % : tracé natif PencilKit, sans aucun filtre (réactivité maximale).
        let live = !(textMode || lassoMode || handMode) && model.liveStabilization
        canvas.drawingGestureRecognizer.isEnabled = !(textMode || lassoMode || handMode) && !live
        c.live.gesture.isEnabled = live
        c.live.gesture.allowedTouchTypes = (model.fingerDrawing ? [UITouch.TouchType.direct, .pencil] : [UITouch.TouchType.pencil])
            .map { NSNumber(value: $0.rawValue) }
        // Le stylet ne doit jamais faire défiler pendant qu'il écrit.
        canvas.panGestureRecognizer.allowedTouchTypes = live
            ? [NSNumber(value: UITouch.TouchType.direct.rawValue)] : c.defaultPanTypes
        c.container?.isUserInteractionEnabled = textMode || lassoMode || handMode
        canvas.routesTouchesToPages = textMode || lassoMode || handMode
        // En mode lasso, un doigt sélectionne : on fait défiler avec deux doigts.
        canvas.panGestureRecognizer.minimumNumberOfTouches = handMode ? 1 : ((lassoMode || model.fingerDrawing) ? 2 : 1)
        canvas.delaysContentTouches = false

        if c.drawingRevision != model.drawingRevision {
            c.drawingRevision = model.drawingRevision
            c.suppress = true
            canvas.drawing = model.drawing
            c.suppress = false
            c.strokeCount = model.drawing.strokes.count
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
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
        let model: NotebookEditorModel
        weak var canvas: NotebookCanvasView?
        weak var container: UIView?
        var hosts: [UUID: UIHostingController<EditorPageView>] = [:]
        let live = LiveInkController()
        var defaultPanTypes: [NSNumber] = []
        var suppress = false
        var strokeCount = 0
        var drawingRevision: Int
        var layoutRevision: Int
        var scrollToken = 0
        var topInset: CGFloat = 0
        private var fittedWidth: CGFloat = 0
        private var fittedPage: CGFloat = 0
        private var isLayingOut = false

        init(model: NotebookEditorModel) {
            self.model = model
            drawingRevision = model.drawingRevision
            layoutRevision = model.layoutRevision
        }

        // MARK: Mise en page

        func layout() {
            guard !isLayingOut, let canvas, let container else { return }
            isLayingOut = true
            defer { isLayingOut = false }
            let w = canvas.bounds.width
            guard w > 0 else { return }
            let total = model.totalSize
            let pageW = total.width

            let widest = max(model.widths.max() ?? PageMetrics.width, PageMetrics.width)
            if abs(w - fittedWidth) > 1 || widest != fittedPage {
                fittedWidth = w
                fittedPage = widest
                let margin: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 48 : 16
                let fit = (w - margin) / widest
                canvas.minimumZoomScale = fit * 0.5
                canvas.maximumZoomScale = fit * 5
                canvas.zoomScale = fit
            }
            let z = canvas.zoomScale
            container.transform = .identity
            container.bounds = CGRect(origin: .zero, size: total)
            container.transform = CGAffineTransform(scaleX: z, y: z)
            let scaled = CGSize(width: pageW * z, height: total.height * z)
            canvas.alwaysBounceHorizontal = model.layoutHorizontal
            canvas.alwaysBounceVertical = !model.layoutHorizontal
            container.center = CGPoint(x: scaled.width / 2, y: scaled.height / 2)
            if canvas.contentSize != scaled { canvas.contentSize = scaled }
            let insetX = model.layoutHorizontal ? 12 : max((canvas.bounds.width - scaled.width) / 2, 0)
            let inset = UIEdgeInsets(top: topInset, left: insetX, bottom: canvas.safeAreaInsets.bottom + 90, right: insetX)
            if canvas.contentInset != inset { canvas.contentInset = inset }
            updateVisiblePages()
        }

        func pagesChanged() {
            for (id, host) in hosts where !model.pageIDs.contains(id) {
                host.view.removeFromSuperview()
                hosts[id] = nil
            }
            layout()
        }

        private func updateVisiblePages() {
            guard let canvas, let container else { return }
            let z = max(canvas.zoomScale, 0.01)
            let visibleRect = CGRect(x: canvas.contentOffset.x / z, y: canvas.contentOffset.y / z,
                                     width: canvas.bounds.width / z, height: canvas.bounds.height / z).insetBy(dx: -600, dy: -600)
            var visible = Set<UUID>()
            for (i, id) in model.pageIDs.enumerated() {
                guard let frame = model.pageFrame(i), frame.intersects(visibleRect) else { continue }
                visible.insert(id)
                let host: UIHostingController<EditorPageView>
                if let h = hosts[id] {
                    host = h
                } else {
                    host = UIHostingController(rootView: EditorPageView(model: model, pageID: id))
                    host.view.backgroundColor = .white
                    host.safeAreaRegions = []
                    host.view.layer.shadowColor = UIColor.black.cgColor
                    host.view.layer.shadowOpacity = 0.12
                    host.view.layer.shadowRadius = 8
                    host.view.layer.shadowOffset = CGSize(width: 0, height: 2)
                    container.addSubview(host.view)
                    hosts[id] = host
                }
                if host.view.frame != frame {
                    host.view.frame = frame
                    host.view.layer.shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: frame.size)).cgPath
                }
            }
            for (id, host) in hosts where !visible.contains(id) {
                host.view.removeFromSuperview()
                hosts[id] = nil
                model.releaseImages(for: id)
            }
            let center = CGPoint(x: (canvas.contentOffset.x + canvas.bounds.width / 2) / z,
                                 y: (canvas.contentOffset.y + canvas.bounds.height / 2) / z)
            DispatchQueue.main.async { [model] in model.updateCurrentPage(center: center) }
        }

        func scroll(to index: Int) {
            guard let canvas, let frame = model.pageFrame(index) else { return }
            let z = canvas.zoomScale
            if model.layoutHorizontal {
                let x = frame.minX * z - canvas.contentInset.left
                let maxX = max(canvas.contentSize.width - canvas.bounds.width + canvas.contentInset.right, -canvas.contentInset.left)
                canvas.setContentOffset(CGPoint(x: min(max(x, -canvas.contentInset.left), maxX), y: -canvas.contentInset.top),
                                        animated: true)
            } else {
                let y = frame.minY * z - canvas.contentInset.top + 8
                let maxY = max(canvas.contentSize.height - canvas.bounds.height + canvas.contentInset.bottom, -canvas.contentInset.top)
                canvas.setContentOffset(CGPoint(x: canvas.contentOffset.x, y: min(max(y, -canvas.contentInset.top), maxY)), animated: true)
            }
        }

        // MARK: Tirer au-delà de la dernière page → nouvelle page

        private static let pullDistance: CGFloat = 110

        /// Distance tirée au-delà de la fin du carnet (vers le bas, ou vers la droite en défilement horizontal).
        private func overscroll(_ s: UIScrollView) -> CGFloat {
            if model.layoutHorizontal {
                return s.contentOffset.x + s.bounds.width - (s.contentSize.width + s.contentInset.right)
            }
            return s.contentOffset.y + s.bounds.height - (s.contentSize.height + s.contentInset.bottom)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateVisiblePages()
            let p = scrollView.isDragging ? min(max(overscroll(scrollView) / Self.pullDistance, 0), 1) : 0
            if abs(p - model.pullProgress) > 0.02 || (p == 0) != (model.pullProgress == 0) {
                if p >= 1 && model.pullProgress < 1 { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                model.pullProgress = p
            }
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            if overscroll(scrollView) >= Self.pullDistance && !model.pageIDs.isEmpty {
                DispatchQueue.main.async { [model] in model.addPageAtEnd() }
            }
            model.pullProgress = 0
        }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { layout() }

        // MARK: Encre

        /// Outil, couleur et épaisseur du trait stabilisé (mêmes valeurs que l'outil PencilKit).
        func liveConfig() -> LiveInkController.Config? {
            guard let ink = model.pkTool as? PKInkingTool else { return nil }
            let hl = model.tool == .highlighter
            return LiveInkController.Config(inkType: ink.inkType, color: ink.color, width: ink.width,
                                            amount: hl ? model.highlighterStabilization : model.penStabilization,
                                            straight: hl && model.highlighterStraight)
        }

        /// Trait stabilisé terminé : formes, pointillés, puis ajout au dessin (un seul « annuler »).
        func finishLive(_ stroke: PKStroke) {
            guard let canvas else { return }
            var strokes = [stroke]
            if model.shapeSnap, !(model.tool == .highlighter && model.highlighterStraight), let shape = ShapeSnapper.snap(stroke) {
                strokes = [shape]
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if model.dashed, model.tool == .pen { strokes = DashMaker.dashes(from: strokes[0]) }
            var d = canvas.drawing
            d.strokes.append(contentsOf: strokes)
            suppress = true
            canvas.drawing = d
            suppress = false
            strokeCount = d.strokes.count
            model.drawingChanged(d)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !suppress else { return }
            var d = canvasView.drawing
            // Tracé natif (stabilisation à 0 %) : formes et pointillés seulement, aucun lissage.
            if d.strokes.count == strokeCount + 1, canvasView.tool is PKInkingTool, let last = d.strokes.last {
                var replacement: [PKStroke]?
                if model.shapeSnap, let shape = ShapeSnapper.snap(last) {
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
                    canvasView.drawing = d
                    suppress = false
                }
            }
            strokeCount = d.strokes.count
            model.drawingChanged(d)
        }

        // MARK: Apple Pencil (double-tap)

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

    private var isKeyboard: Bool { model.slide(pageID)?.isKeyboard ?? false }
    private var typing: Bool { isKeyboard && model.tool == .text }

    private var pageContent: PageContent {
        var c = model.content(for: pageID)
        if typing { c.richText = nil }          // la zone d'écriture prend le relais
        return c
    }

    var body: some View {
        let size = RichText.textSize(pageWidth: model.slide(pageID)?.pageWidth ?? PageMetrics.width,
                                     pageHeight: model.slide(pageID)?.pageMinHeight ?? PageMetrics.minHeight)
        PageContentView(content: pageContent)
            .overlay(alignment: .topLeading) {
                if typing {
                    RichTextEditor(model: model, pageID: pageID)
                        .frame(width: size.width, height: size.height)
                        .padding(PageMetrics.margin)
                }
            }
            .overlay {
                // Mode Naviguer : toucher le texte d'une diapo l'ouvre pour le modifier.
                if model.tool == .hand {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { p in
                            if let id = model.photoTextHit(at: p, on: pageID) { model.photoRequest = .editText(id) }
                        }
                }
            }
            .overlay {
                if model.tool == .lasso, model.slide(pageID)?.isCover == false {
                    SelectionLayer(model: model, pageID: pageID)
                }
            }
            .overlay {
                TextBoxesLayer(boxes: model.boxesBinding(pageID),
                               selectedID: Binding(get: { model.selectedBoxID }, set: { model.selectedBoxID = $0 }),
                               focusID: Binding(get: { model.focusBoxID }, set: { model.focusBoxID = $0 }),
                               interactive: model.tool == .text && !isKeyboard,
                               onAdd: { model.addBox(on: pageID, at: $0) },
                               onFinish: { model.finishBox($0, on: pageID) },
                               onDelete: { model.deleteBox($0, on: pageID) },
                               onCommit: { model.commit() })
                    .allowsHitTesting(model.tool == .text && !isKeyboard)
            }
    }
}
