import Vision
import CoreVideo
import CoreGraphics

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

    /// Détection sur photo originale : rectangles, segmentation et preuve de bord
    /// mesurée sur une petite copie de luminance. Le recadrage reste en pleine résolution.
    static func detect(in cg: CGImage, preferred: Quad? = nil, thorough: Bool = false,
                       liveReference: [UInt8]? = nil, liveAnchor: Quad? = nil) -> Quad? {
        let size = CGSize(width: cg.width, height: cg.height)
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        let rect = rectangleRequest(minSize: 0.04)
        let seg = VNDetectDocumentSegmentationRequest()
        try? handler.perform([rect, seg])
        var candidates = ranked(rect.results ?? [], size: size)
        if let s = seg.results?.first, s.confidence > 0.5 {
            let q = Quad(s)
            candidates.append((q, score(q, confidence: s.confidence * 0.9, size: size)))
        }
        if thorough {
            // Deuxième passe dédiée aux projections lointaines et peu contrastées.
            let small = rectangleRequest(minSize: 0.02)
            small.minimumConfidence = 0.3
            small.maximumObservations = 20
            try? handler.perform([small])
            candidates += ranked(small.results ?? [], size: size)
        }
        let raster = luminance(cg)
        let hint: Quad? = preferred.flatMap { $0 == .full ? nil : $0 }
        let rankedCandidates = candidates.compactMap { candidate -> (quad: Quad, score: Double)? in
            let points = candidate.quad.points
            guard candidate.score > 0, CropHandleGeometry.valid(points) else { return nil }
            let evidence = raster.map { image in
                PhotoCropEvidence.boundary(points) { image.sample($0) }
            } ?? 0
            let prior = hint.map { PhotoCropEvidence.overlap(points, $0.points) } ?? 0
            if thorough, raster != nil, evidence < 0.08, liveReference == nil { return nil }
            let weighted = candidate.score * (0.65 + 0.70 * evidence) * (1 + 0.15 * prior)
            return (candidate.quad, weighted)
        }.sorted { $0.score > $1.score }
        // Le rectangle de la photo doit correspondre au contenu réellement visé.
        // Échantillonnage sur la petite luminance déjà calculée, jamais sur 20
        // images pleine résolution. Les quatre rotations traitent le passage EXIF.
        if let liveReference, let raster {
            var matches: [(quad: Quad, score: Double)] = []
            for candidate in rankedCandidates.prefix(12) {
                let corners = candidate.quad.points
                var evidence: Double?
                for rotation in 0..<4 {
                    let rotated = (0..<4).map { corners[($0+rotation)%4] }
                    guard let signature = raster.courseSignature(rotated),
                          let value = CourseStillEvidence.score(reference: liveReference, candidate: signature) else { continue }
                    evidence = max(evidence ?? 0, value)
                }
                if let evidence { matches.append((candidate.quad, evidence)) }
            }
            matches.sort { $0.score > $1.score }
            guard let match = matches.first else {
                // Le texte peut avoir changé pendant le déclenchement. À défaut
                // de preuve visuelle, exiger un contour réel, une géométrie
                // quasi identique au verrou et aucune autre région crédible.
                guard let liveAnchor else { return nil }
                let geometric = rankedCandidates.compactMap { candidate -> (quad: Quad, score: Double)? in
                    let affinity = CourseTargetGeometry.stillAffinity(candidate.quad.points, anchor: liveAnchor.points)
                    let edge = PhotoCropEvidence.boundary(candidate.quad.points) { raster.sample($0) }
                    return affinity >= 0.78 && edge >= 0.15 ? (candidate.quad, affinity) : nil
                }.sorted { $0.score > $1.score }
                guard let best = geometric.first, !geometric.dropFirst().contains(where: {
                    $0.score >= best.score-0.08 && PhotoCropEvidence.overlap(best.quad.points,$0.quad.points) < 0.65
                }) else { return nil }
                return best.quad
            }
            if matches.dropFirst().contains(where: {
                $0.score >= match.score - 0.09 && PhotoCropEvidence.overlap(match.quad.points, $0.quad.points) < 0.60
            }) { return nil }
            return match.quad
        }
        guard let best = rankedCandidates.first else { return nil }
        // Si deux régions distinctes sont presque équivalentes, ne pas inventer
        // un recadrage. Le mode explicite laisse le cadre utilisateur intact.
        if thorough, rankedCandidates.dropFirst().contains(where: {
            $0.score >= best.score * 0.92 && PhotoCropEvidence.overlap(best.quad.points, $0.quad.points) < 0.45
        }) { return nil }
        return best.quad
    }

    private struct Luminance {
        let width: Int, height: Int
        let bytes: [UInt8]
        func courseSignature(_ points: [CGPoint]) -> [UInt8]? {
            guard let projection = CourseTargetGeometry.Projection(points) else { return nil }
            let w = CourseStillEvidence.width, h = CourseStillEvidence.height
            var result = [UInt8](repeating: 0, count: w*h)
            for y in 0..<h { for x in 0..<w {
                var sum = 0.0
                for sy in 0..<2 { for sx in 0..<2 {
                    let u = 0.025 + 0.95 * (CGFloat(x)+(CGFloat(sx)+0.5)/2)/CGFloat(w)
                    let v = 0.025 + 0.95 * (CGFloat(y)+(CGFloat(sy)+0.5)/2)/CGFloat(h)
                    guard let value = sample(projection.point(u: u, v: v)) else { return nil }
                    sum += value
                } }
                result[y*w+x] = UInt8(sum/4)
            } }
            return result
        }
        func sample(_ p: CGPoint) -> Double? {
            guard p.x.isFinite, p.y.isFinite, p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1 else { return nil }
            let x = min(width - 1, Int(p.x * CGFloat(width)))
            let y = min(height - 1, Int(p.y * CGFloat(height)))
            return Double(bytes[y * width + x])
        }
    }

    private static func luminance(_ cg: CGImage) -> Luminance? {
        let scale = min(1.0, 640.0 / Double(max(cg.width, cg.height)))
        let w = max(1, Int(Double(cg.width) * scale)), h = max(1, Int(Double(cg.height) * scale))
        var bytes = [UInt8](repeating: 0, count: w * h)
        let rendered = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return rendered ? Luminance(width: w, height: h, bytes: bytes) : nil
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
