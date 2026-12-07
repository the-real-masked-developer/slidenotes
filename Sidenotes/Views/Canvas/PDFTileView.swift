import SwiftUI
import PencilKit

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

