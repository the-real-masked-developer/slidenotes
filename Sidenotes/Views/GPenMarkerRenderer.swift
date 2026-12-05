import SwiftUI
import UIKit
import PencilKit
import QuartzCore

/// Géométrie commune à l'aperçu, au carnet et à l'export.
@MainActor
enum GPenMarkerRenderer {
    static func supports(_ stroke: PKStroke) -> Bool {
        // Même classification avant/après stockage, à l'écran et à l'export.
        // Les masques éventuels sont traités dans geometry, jamais ignorés.
        InkOrder.isGPenMarker(stroke)
    }

    static func roundPath(_ points: [CGPoint], width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        if points.count == 1 || points.allSatisfy({ GPenTMath.distance(first, $0) < 0.001 }) {
            path.addEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
            return path
        }
        path.addLines(between: points)
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    static func geometry(_ stroke: PKStroke) -> [CGPath] {
        let pts = Array(stroke.path)
        guard !pts.isEmpty else { return [] }
        let ratio = InkCalibration.ratio(.monoline)
        let width = max(0.05, pts.map { $0.size.width }.reduce(0, +) / CGFloat(pts.count) * ratio)
        var transform = stroke.transform
        // Une seule couverture par geste, même si le chemin repasse sur lui-même.
        // Deux PKStroke distincts restent composés séparément en source-over.
        let coverage = roundPath(pts.map(\.location), width: width)
        let visible: CGPath
        if let mask = stroke.mask {
            // Le masque PencilKit est exprimé AVANT la transformation du
            // trait. Intersecter les surfaces, pas uniquement l'axe du trait :
            // une gomme peut enlever le bord sans toucher le centre.
            if mask.isEmpty {
                // Un masque vide n'est équivalent à l'absence de masque que
                // si PencilKit confirme explicitement que tout l'axe est visible.
                let ranges = stroke.maskedPathRanges
                guard ranges.count == 1, let range = ranges.first,
                      range.lowerBound <= 0, range.upperBound >= CGFloat(pts.count - 1) else { return [] }
                visible = coverage
            } else {
                let clip = mask.cgPath.normalized(using: mask.usesEvenOddFillRule ? .evenOdd : .winding)
                visible = coverage.intersection(clip, using: .winding)
            }
        } else {
            visible = coverage
        }
        guard !visible.isEmpty, let path = visible.copy(using: &transform) else { return [] }
        return [path]
    }

    static func render(_ strokes: [PKStroke], rect: CGRect, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: -rect.minX, y: -rect.minY)
            for s in strokes {
                if supports(s) {
                    cg.setFillColor(s.ink.color.cgColor)
                    for path in geometry(s) {
                        cg.addPath(path)
                        cg.fillPath()
                    }
                } else {
                    let r = s.renderBounds.insetBy(dx: -4, dy: -4)
                    guard r.width > 0, r.height > 0 else { continue }
                    PKDrawing(strokes: [s]).image(from: r, scale: scale).draw(in: r)
                }
            }
        }
    }

    static func image(_ strokes: [PKStroke], rect: CGRect, scale: CGFloat) -> UIImage {
        let marks = strokes.filter(InkOrder.isHighlight)
        let ink = strokes.filter { !InkOrder.isHighlight($0) }
        guard !marks.isEmpty else { return PKDrawing(strokes: ink).image(from: rect, scale: scale) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            let bounds = CGRect(origin: .zero, size: rect.size)
            render(marks, rect: rect, scale: scale).draw(in: bounds)
            if !ink.isEmpty { PKDrawing(strokes: ink).image(from: rect, scale: scale).draw(in: bounds) }
        }
    }
}

/// Les formes de surligneur restent vectorielles pendant le zoom. Les calques
/// sont reconstruits seulement quand l'encre change, pas pendant les touchers.
@MainActor
final class GPenMarkerView: UIView {
    private var paths: [(CGPath, CGColor)] = []
    private var lastStrokes: [PKStroke] = []
    private let content = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.addSublayer(content)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setStrokes(_ strokes: [PKStroke]) {
        // PKStroke ne garantit pas une égalité géométrique ; le dessin sérialisé
        // identifie aussi les positions et les changements de masque.
        guard PKDrawing(strokes: lastStrokes).dataRepresentation() != PKDrawing(strokes: strokes).dataRepresentation()
              || paths.isEmpty && !strokes.isEmpty else { return }
        lastStrokes = strokes
        paths = strokes.filter(GPenMarkerRenderer.supports).flatMap { s in
            GPenMarkerRenderer.geometry(s).map { ($0, s.ink.color.cgColor) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.sublayers?.forEach { $0.removeFromSuperlayer() }
        for (path, color) in paths {
            let l = CAShapeLayer()
            l.path = path
            l.fillColor = color
            l.fillRule = .nonZero
            content.addSublayer(l)
        }
        CATransaction.commit()
    }

    func setZoom(_ zoom: CGFloat) {
        let transform = CGAffineTransform(scaleX: zoom, y: zoom)
        guard content.affineTransform() != transform else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.anchorPoint = .zero
        content.position = .zero
        content.setAffineTransform(transform)
        CATransaction.commit()
    }
}


// MARK: - Composition du surlignage par surface

/// Un trait est préparé une seule fois par page. Les surfaces visibles
/// (papier, images) partagent cette géométrie, sans refaire de raster plein
/// écran pendant chaque mouvement du Pencil.
@MainActor
final class PageMarkerSource {
    enum Paint {
        case vector(CGPath, CGColor)
        case raster(UIImage, CGRect)
    }

    private(set) var paints: [Paint] = []
    private(set) var active: [Paint] = []
    private var data: Data?
    private let surfaces = NSHashTable<PageMarkerSurface>.weakObjects()

    static func prepare(_ strokes: [PKStroke]) -> [Paint] {
        strokes.flatMap { stroke -> [Paint] in
            if GPenMarkerRenderer.supports(stroke) {
                return GPenMarkerRenderer.geometry(stroke).map { .vector($0, stroke.ink.color.cgColor) }
            }
            let rect = stroke.renderBounds.insetBy(dx: -4, dy: -4)
            guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else { return [] }
            let scale = min(3, 2048 / max(rect.width, rect.height))
            return [.raster(GPenMarkerRenderer.render([stroke], rect: rect, scale: scale), rect)]
        }
    }

    func attach(_ surface: PageMarkerSurface) {
        surfaces.add(surface)
        surface.setCommitted(paints)
        surface.setActive(active)
    }

    func detach(_ surface: PageMarkerSurface) { surfaces.remove(surface) }

    func setCommitted(_ strokes: [PKStroke]) {
        let next = PKDrawing(strokes: strokes).dataRepresentation()
        guard next != data else { return }
        data = next
        paints = Self.prepare(strokes)
        for surface in surfaces.allObjects { surface.setCommitted(paints) }
    }

    func setActive(_ stroke: PKStroke?) {
        if stroke == nil && active.isEmpty { return }
        active = Self.prepare(stroke.map { [$0] } ?? [])
        for surface in surfaces.allObjects { surface.setActive(active) }
    }
}

/// Surface de rendu passive, dans le repère logique de la page. Les calques
/// d'un geste sont indépendants des calques persistés.
@MainActor
final class PageMarkerSurface: UIView {
    private let committed = CALayer()
    private let live = CALayer()
    private weak var source: PageMarkerSource?
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true
        for group in [committed, live] {
            group.anchorPoint = .zero
            group.position = .zero
            layer.addSublayer(group)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ next: PageMarkerSource, transform: CGAffineTransform) {
        if source !== next {
            source?.detach(self)
            source = next
            next.attach(self)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for group in [committed, live] where group.affineTransform() != transform {
            group.setAffineTransform(transform)
        }
        CATransaction.commit()
    }

    private func replace(_ group: CALayer, with paints: [PageMarkerSource.Paint]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        group.sublayers?.forEach { $0.removeFromSuperlayer() }
        for paint in paints {
            switch paint {
            case let .vector(path, color):
                let l = CAShapeLayer()
                l.path = path
                l.fillColor = color
                l.fillRule = .nonZero
                group.addSublayer(l)
            case let .raster(image, rect):
                let l = CALayer()
                l.frame = rect
                l.contents = image.cgImage
                l.contentsGravity = .resize
                group.addSublayer(l)
            }
        }
        CATransaction.commit()
    }

    func setCommitted(_ paints: [PageMarkerSource.Paint]) { replace(committed, with: paints) }
    func setActive(_ paints: [PageMarkerSource.Paint]) {
        if paints.count == 1, case let .vector(path, color) = paints[0],
           live.sublayers?.count == 1, let shape = live.sublayers?.first as? CAShapeLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shape.path = path
            shape.fillColor = color
            CATransaction.commit()
        } else {
            replace(live, with: paints)
        }
    }
}

@MainActor
private struct MarkerReplica: UIViewRepresentable {
    let source: PageMarkerSource
    let transform: CGAffineTransform
    func makeUIView(context: Context) -> PageMarkerSurface {
        let surface = PageMarkerSurface(frame: .zero)
        surface.configure(source, transform: transform)
        return surface
    }
    func updateUIView(_ uiView: PageMarkerSurface, context: Context) {
        uiView.configure(source, transform: transform)
    }
}

/// Les exports utilisent Canvas ; le carnet utilise des répliques vectorielles
/// UIKit mises à jour directement. Même géométrie et mêmes couleurs.
@MainActor
enum PageMarkerPresentation {
    case live(PageMarkerSource)
    case snapshot([PageMarkerSource.Paint])

    @ViewBuilder
    func view(transform: CGAffineTransform = .identity) -> some View {
        switch self {
        case .live(let source):
            MarkerReplica(source: source, transform: transform).allowsHitTesting(false)
        case .snapshot(let paints):
            Canvas { context, _ in
                var ctx = context
                ctx.transform = transform
                for paint in paints {
                    switch paint {
                    case let .vector(path, color):
                        ctx.fill(Path(path), with: .color(Color(cgColor: color)))
                    case let .raster(image, rect):
                        ctx.draw(Image(uiImage: image), in: rect)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Le marqueur est appliqué à la couleur de l'objet mais ne modifie pas son
/// alpha (source-atop). Une image semi-transparente laisse donc apparaître
/// exactement le texte et le surlignage placés derrière, sans double alpha.
@MainActor
struct MarkedImage<Content: View>: View {
    let marker: PageMarkerPresentation?
    let center: CGPoint
    var rotation: Double = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let marker {
            content()
                .overlay {
                    GeometryReader { g in
                        let transform = CGAffineTransform(translationX: -center.x, y: -center.y)
                            .concatenating(CGAffineTransform(rotationAngle: -CGFloat(rotation)))
                            .concatenating(CGAffineTransform(translationX: g.size.width / 2, y: g.size.height / 2))
                        marker.view(transform: transform)
                            .blendMode(.sourceAtop)
                    }
                    .allowsHitTesting(false)
                }
                .compositingGroup()
        } else {
            content()
        }
    }
}
