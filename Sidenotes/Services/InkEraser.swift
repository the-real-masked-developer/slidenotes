import UIKit
import PencilKit

/// Masques locaux au PKStroke : aucune reconstruction de la géométrie.
enum InkMask {
    static func visible(_ stroke: PKStroke) -> CGPath? {
        guard let mask = stroke.mask else { return nil }
        if mask.isEmpty, stroke.maskedPathRanges.count == 1,
           let range = stroke.maskedPathRanges.first,
           range.lowerBound <= 0, range.upperBound >= CGFloat(stroke.path.count - 1) {
            return nil
        }
        return mask.cgPath.normalized(using: mask.usesEvenOddFillRule ? .evenOdd : .winding)
    }

    static func equal(_ a: CGPath?, _ b: CGPath?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return CFEqual(a, b)
        default: return false
        }
    }

    static func setting(_ visible: CGPath?, on stroke: PKStroke) -> PKStroke {
        var copy = stroke
        copy.mask = visible.map { UIBezierPath(cgPath: $0) }
        return copy
    }

    /// Une découpe intérieure doit être détectée même si les bounds restent identiques.
    static func hash(_ stroke: PKStroke, into hasher: inout Hasher) {
        guard let mask = stroke.mask else { hasher.combine(false); return }
        hasher.combine(true)
        hasher.combine(mask.usesEvenOddFillRule)
        var pathHash = Hasher()
        mask.cgPath.applyWithBlock { pointer in
            let element = pointer.pointee
            pathHash.combine(element.type.rawValue)
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            for i in 0..<count {
                pathHash.combine(element.points[i].x)
                pathHash.combine(element.points[i].y)
            }
        }
        hasher.combine(pathHash.finalize())
    }

    /// Deux découpes concurrentes ne doivent pas restaurer des pixels effacés.
    static func merge(base: PKStroke?, ours: PKStroke, theirs: PKStroke) -> PKStroke? {
        let o = visible(ours), t = visible(theirs)
        if equal(o, t) { return theirs }
        if let base {
            let b = visible(base)
            if equal(o, b) { return theirs }
            if equal(t, b) { return setting(o, on: theirs) }
        }
        switch (o, t) {
        case (nil, _): return theirs
        case (_, nil): return setting(o, on: theirs)
        case let (o?, t?):
            let intersection = o.intersection(t, using: .winding)
            return intersection.isEmpty ? nil : setting(intersection, on: theirs)
        }
    }
}

@MainActor
enum InkEraser {
    static func coverage(_ points: [CGPoint], width: CGFloat) -> CGPath {
        guard width.isFinite, width > 0 else { return CGMutablePath() }
        return GPenMarkerRenderer.roundPath(points, width: width).normalized(using: .winding)
    }

    private static func bounds(_ stroke: PKStroke) -> CGRect {
        if GPenMarkerRenderer.supports(stroke) {
            return GPenMarkerRenderer.geometry(stroke).reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
        }
        return stroke.renderBounds
    }

    /// Tester la couverture réelle, pas seulement la boîte englobante.
    private static func hits(_ stroke: PKStroke, coverage: CGPath, rect: CGRect) -> Bool {
        if GPenMarkerRenderer.supports(stroke) {
            return GPenMarkerRenderer.geometry(stroke).contains {
                !$0.intersection(coverage, using: .winding).isEmpty
            }
        }
        guard !rect.isNull, !rect.isEmpty else { return false }
        let scale = min(3, 384 / max(rect.width, rect.height))
        guard scale.isFinite, scale > 0 else { return false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: -rect.minX, y: -rect.minY)
            cg.addPath(coverage)
            cg.clip()
            PKDrawing(strokes: [stroke]).image(from: rect, scale: scale).draw(in: rect)
        }
        guard let bitmap = image.cgImage, bitmap.width > 0, bitmap.height > 0 else { return false }
        let w = bitmap.width, h = bitmap.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        return pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let cg = CGContext(data: raw.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            cg.draw(bitmap, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] > 0 { return true }
            return false
        }
    }

    /// Retirer la même surface que dans l'aperçu, sans réinitialiser les masques.
    static func erase(_ drawing: PKDrawing, coverage: CGPath, partial: Bool) -> (drawing: PKDrawing, changed: Bool) {
        guard !coverage.isEmpty else { return (drawing, false) }
        let zone = coverage.boundingBoxOfPath
        var changed = false
        var kept: [PKStroke] = []
        kept.reserveCapacity(drawing.strokes.count)
        for stroke in drawing.strokes {
            let b = bounds(stroke)
            let priorMask = partial ? InkMask.visible(stroke) : nil
            // Une découpe peut modifier les bounds PencilKit : conserver aussi
            // l'étendue du masque local, y compris les fragments disjoints.
            var candidate = b
            if let priorMask {
                let maskBounds = priorMask.boundingBoxOfPath.applying(stroke.transform)
                if !maskBounds.isNull && !maskBounds.isInfinite { candidate = candidate.union(maskBounds) }
            }
            let overlap = candidate.intersection(zone)
            // En partiel, soustraire la couverture géométrique de chaque trait qui
            // croise la zone, même si le raster PencilKit local ne détecte pas son alpha.
            // Le trait entier conserve son test de contact strict.
            guard !overlap.isNull, !overlap.isEmpty,
                  partial || hits(stroke, coverage: coverage, rect: overlap) else {
                kept.append(stroke)
                continue
            }
            if !partial {
                changed = true
                continue
            }
            let determinant = stroke.transform.a * stroke.transform.d - stroke.transform.b * stroke.transform.c
            guard determinant.isFinite, abs(determinant) > 0.0000001 else {
                kept.append(stroke)
                continue
            }
            var inverse = stroke.transform.inverted()
            guard let localCut = coverage.copy(using: &inverse) else {
                kept.append(stroke)
                continue
            }
            let outer = CGPath(rect: b.insetBy(dx: -4, dy: -4).applying(inverse), transform: nil)
            let previous = priorMask ?? outer
            guard !previous.intersection(localCut, using: .winding).isEmpty else {
                kept.append(stroke)
                continue
            }
            let visible = previous.subtracting(localCut, using: .winding)
            if InkMask.equal(previous, visible) { kept.append(stroke); continue }
            changed = true
            if visible.isEmpty || CGPath(rect: candidate, transform: nil).subtracting(coverage, using: .winding).isEmpty { continue }
            let edited = InkMask.setting(visible, on: stroke)
            // Comme à la validation d'un nouveau trait GPen T, stabiliser le
            // PKStroke modifié avant le prochain geste. Le test RG-123 rechargeait
            // explicitement le dessin entre gestes ; le canvas, lui, ne le fait pas.
            // Ne sérialiser que le trait touché et conserver les autres intactes.
            let bytes = PKDrawing(strokes: [edited]).dataRepresentation()
            let next: PKStroke
            if let canonical = try? PKDrawing(data: bytes), canonical.strokes.count == 1,
               let restored = canonical.strokes.first {
                next = restored
            } else {
                next = edited
            }
            if GPenMarkerRenderer.supports(next), GPenMarkerRenderer.geometry(next).isEmpty { continue }
            kept.append(next)
        }
        return (changed ? PKDrawing(strokes: kept) : drawing, changed)
    }
}
