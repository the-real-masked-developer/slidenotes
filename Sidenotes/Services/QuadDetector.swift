import Vision
import CoreVideo

enum QuadDetector {
    private static func rectangleRequest(minSize: Float) -> VNDetectRectanglesRequest {
        let r = VNDetectRectanglesRequest()
        r.minimumAspectRatio = 0.2       // diapo 16:9 = 0.56, 4:3 = 0.75 ; vue de côté : plus étroite
        r.maximumAspectRatio = 1.0
        r.minimumSize = minSize          // écran lointain (fond d'amphi) : petit dans la photo
        r.quadratureTolerance = 40       // tolère la perspective (amphi, vue de côté, diapo en partie masquée)
        r.minimumConfidence = 0.4
        r.maximumObservations = 10       // tous les candidats sont notés : la forme de diapo l'emporte
        return r
    }

    /// Note d'un candidat : confiance × taille × forme de diapo (voir `SlideShape`).
    private static func score(_ q: Quad, confidence: Float, size: CGSize) -> Double {
        let corners = q.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        return SlideShape.score(corners: corners, image: size, confidence: Double(confidence))
    }

    private static func ranked(_ obs: [VNRectangleObservation], size: CGSize) -> [(quad: Quad, score: Double)] {
        obs.map { o -> (quad: Quad, score: Double) in
            let q = Quad(o)
            return (q, score(q, confidence: o.confidence, size: size))
        }
        .filter { $0.score > 0 }
        .sorted { $0.score > $1.score }
    }

    /// Détection précise sur la photo haute définition (déjà redressée) : rectangles ET contour de document,
    /// le meilleur candidat (forme de diapo, taille, confiance) est gardé.
    static func detect(in cg: CGImage) -> Quad? {
        let size = CGSize(width: cg.width, height: cg.height)
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        let rect = rectangleRequest(minSize: 0.08)
        let seg = VNDetectDocumentSegmentationRequest()
        try? handler.perform([rect, seg])
        var candidates = ranked(rect.results ?? [], size: size)
        if let s = seg.results?.first, s.confidence > 0.5 {
            let q = Quad(s)
            candidates.append((q, score(q, confidence: s.confidence * 0.9, size: size)))
        }
        return candidates.max { $0.score < $1.score }?.quad
    }

    /// Détection temps réel sur le flux vidéo (repère capteur = repère "capture device").
    /// Renvoie tous les candidats, du plus probable au moins probable : la caméra garde celui qu'elle suit déjà
    /// (pas de saut d'un rectangle à l'autre). Si aucun rectangle n'est trouvé, la segmentation de document prend le relais.
    static func detectLiveCandidates(in buffer: CVPixelBuffer, locked: Quad? = nil, course: Bool = false) -> [Quad] {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        let rect = rectangleRequest(minSize: course ? 0.04 : 0.1)
        if let locked, let roi = CourseTargetGeometry.visionROI(locked.points) { rect.regionOfInterest = roi }
        try? handler.perform([rect])
        let found = ranked(rect.results ?? [], size: size).map { $0.quad }
        if let locked { return found.filter { CourseTargetGeometry.matches($0.points, anchor: locked.points) } }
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
