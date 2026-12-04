import UIKit
import PencilKit
import QuartzCore

/// Géométrie commune à l'aperçu, au carnet et à l'export.
@MainActor
enum GPenMarkerRenderer {
    static func supports(_ stroke: PKStroke) -> Bool {
        // Un masque PencilKit n'est pas un type d'encre : après sérialisation
        // il peut être présent même pour un marqueur ordinaire. Ne pas
        // basculer vers un autre rendu à cause de sa seule présence.
        stroke.ink.inkType == .monoline && InkOrder.isHighlight(stroke)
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
