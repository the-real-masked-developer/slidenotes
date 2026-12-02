import Vision
import CoreVideo

enum QuadDetector {
    private static func rectangleRequest(minSize: Float) -> VNDetectRectanglesRequest {
        let r = VNDetectRectanglesRequest()
        r.minimumAspectRatio = 0.25      // diapo 16:9 = 0.56, 4:3 = 0.75
        r.maximumAspectRatio = 1.0
        r.minimumSize = minSize
        r.quadratureTolerance = 38       // tolère la perspective (amphi, vue de côté, diapo en partie masquée)
        r.minimumConfidence = 0.5
        r.maximumObservations = 6
        return r
    }

    private static func best(_ obs: [VNRectangleObservation]) -> VNRectangleObservation? {
        obs.max { score($0) < score($1) }
    }

    private static func score(_ o: VNRectangleObservation) -> CGFloat {
        CGFloat(o.confidence) * Quad(o).area.squareRoot()
    }

    /// Détection précise sur la photo haute définition (déjà redressée).
    static func detect(in cg: CGImage) -> Quad? {
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        let rect = rectangleRequest(minSize: 0.15)
        try? handler.perform([rect])
        if let b = best(rect.results ?? []) { return Quad(b) }

        let seg = VNDetectDocumentSegmentationRequest()
        try? handler.perform([seg])
        if let s = seg.results?.first, s.confidence > 0.5 { return Quad(s) }
        return nil
    }

    /// Détection temps réel sur le flux vidéo (repère capteur = repère "capture device").
    /// Renvoie tous les candidats, du plus probable au moins probable : la caméra garde celui qu'elle suit déjà
    /// (pas de saut d'un rectangle à l'autre). Si aucun rectangle n'est trouvé, la segmentation de document prend le relais.
    static func detectLiveCandidates(in buffer: CVPixelBuffer) -> [Quad] {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        let rect = rectangleRequest(minSize: 0.15)
        rect.minimumConfidence = 0.4
        try? handler.perform([rect])
        let found = (rect.results ?? []).sorted { score($0) > score($1) }.map(Quad.init)
        if !found.isEmpty { return found }
        let seg = VNDetectDocumentSegmentationRequest()
        try? handler.perform([seg])
        if let s = seg.results?.first, s.confidence > 0.5 { return [Quad(s)] }
        return []
    }

    static func detectLive(in buffer: CVPixelBuffer) -> Quad? { detectLiveCandidates(in: buffer).first }
}

extension Quad {
    /// Vision : origine en bas à gauche → on retourne l'axe Y.
    init(_ o: VNRectangleObservation) {
        func f(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: 1 - p.y) }
        self.init(topLeft: f(o.topLeft), topRight: f(o.topRight),
                  bottomRight: f(o.bottomRight), bottomLeft: f(o.bottomLeft))
    }
}
