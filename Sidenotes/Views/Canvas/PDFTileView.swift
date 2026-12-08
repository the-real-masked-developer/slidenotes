import SwiftUI
import CoreGraphics
import Observation

/// Une page dispose de ses propres documents de dessin, distincts du cache
/// de présentation/export. Chaque callback Core Animation emprunte un document
/// exclusivement ; le verrou protège uniquement le petit pool, jamais le dessin.
/// Les octets de la génération restent fixes lors d'un changement de zoom.
/// @unchecked Sendable : Data immuable, pool privé protégé par NSLock et
/// chaque CGPDFDocument/CGPDFPage utilisé exclusivement pendant son emprunt.
final class PDFTileDrawing: @unchecked Sendable {
    private let data: Data
    private let lock = NSLock()
    private var idle: [CGPDFDocument]

    init?(data: Data) {
        guard let document = Self.open(data), document.numberOfPages > 0 else { return nil }
        self.data = data
        idle = [document]
    }

    private static func open(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    private func take() -> CGPDFDocument? {
        lock.lock()
        let cached = idle.popLast()
        lock.unlock()
        return cached ?? Self.open(data)
    }

    private func put(_ document: CGPDFDocument) {
        lock.lock()
        // Limiter la rétention au repos, sans limiter les demandes concurrentes
        // que Core Animation a déjà admises.
        if idle.count < 2 { idle.append(document) }
        lock.unlock()
    }

    func draw(in ctx: CGContext, bounds: CGRect) {
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(ctx.boundingBoxOfClipPath)
        guard bounds.width > 0, bounds.height > 0, let document = take() else { return }
        defer { put(document) }
        guard let page = document.page(at: 1) else { return }
        let box = page.getBoxRect(.cropBox)
        let rotated = ((page.rotationAngle % 360) + 360) % 180 != 0
        let w = rotated ? box.height : box.width, h = rotated ? box.width : box.height
        guard w > 0, h > 0 else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.setRenderingIntent(.defaultIntent)
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: bounds.width / w, y: -bounds.height / h)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h),
                                                 rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }
}

/// Indique si le calque PDF existe réellement : garder le rendu SwiftUI
/// de référence si l'ouverture indépendante des octets échoue.
@MainActor @Observable
final class PagePDFTileState {
    var available = false
}

/// Page PDF dessinée par tuiles à la résolution de l'écran pour le zoom actuel.
final class PDFTileView: UIView {
    final class Tiled: CATiledLayer {
        override class func fadeDuration() -> CFTimeInterval { 0.08 }
    }
    override class var layerClass: AnyClass { Tiled.self }
    /// L'identité de présentation reste sur MainActor. Le callback asynchrone
    /// n'y accède jamais, ni aux bounds/layer UIKit.
    let document: CGPDFDocument
    nonisolated let renderBounds: CGRect
    nonisolated let tileDrawing: PDFTileDrawing

    init(frame: CGRect, document: CGPDFDocument, drawing: PDFTileDrawing) {
        self.document = document
        self.renderBounds = CGRect(origin: .zero, size: frame.size)
        self.tileDrawing = drawing
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .white
        isUserInteractionEnabled = false
        clipsToBounds = true
        if let t = layer as? CATiledLayer {
            t.tileSize = CGSize(width: 512, height: 512)
            t.levelsOfDetail = 4
            t.levelsOfDetailBias = 3
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func matches(document: CGPDFDocument, size: CGSize) -> Bool {
        self.document === document && renderBounds.size == size
    }

    // CATiledLayer appelle ce sélecteur Objective-C sur ses threads de dessin.
    // Ne jamais réintroduire l'isolation MainActor héritée de UIView.
    nonisolated override func draw(_ layer: CALayer, in ctx: CGContext) {
        tileDrawing.draw(in: ctx, bounds: renderBounds)
    }
}
