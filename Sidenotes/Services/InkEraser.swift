import UIKit
import PencilKit

/// Masques locaux au PKStroke : aucune reconstruction de la géométrie.
enum InkMask {
    // Reconnaître la sentinelle PencilKit sans normaliser un CGPath
    // quand le caller demande seulement la présence d'un masque.
    private static func explicitMask(_ stroke: PKStroke) -> UIBezierPath? {
        guard let mask = stroke.mask else { return nil }
        if mask.isEmpty, stroke.maskedPathRanges.count == 1,
           let range = stroke.maskedPathRanges.first,
           range.lowerBound <= 0, range.upperBound >= CGFloat(stroke.path.count - 1) {
            return nil
        }
        return mask
    }

    static func hasVisibleMask(_ stroke: PKStroke) -> Bool { explicitMask(stroke) != nil }

    static func visible(_ stroke: PKStroke) -> CGPath? {
        guard let mask = explicitMask(stroke) else { return nil }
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

/// Le masque persistant est exprimé dans le repère du trait. Ne pas demander
/// à PencilKit de déduire à nouveau les fragments pour chaque raster :
/// le même masque explicite sert au hit-test, au rendu de secours et aux tuiles.
@MainActor
enum MaskedInkRaster {
    static func hasMask(_ stroke: PKStroke) -> Bool {
        InkMask.hasVisibleMask(stroke)
    }

    /// Une empreinte conservatrice indépendante des bounds d'un PKStroke
    /// déjà masqué. Les deux fragments d'un même trait restent indexables.
    struct PreparedStroke {
        let stroke: PKStroke
        let unmasked: PKStroke?
        let pageMask: CGPath?
        let bounds: CGRect
        let rasterBounds: CGRect
        let masked: Bool
    }

    static func prepare(_ stroke: PKStroke) -> PreparedStroke {
        guard let local = InkMask.visible(stroke) else {
            let bounds = stroke.renderBounds
            return .init(stroke: stroke, unmasked: nil, pageMask: nil, bounds: bounds,
                         rasterBounds: bounds, masked: false)
        }
        guard !local.isEmpty else {
            return .init(stroke: stroke, unmasked: nil, pageMask: nil, bounds: .null, rasterBounds: .null, masked: true)
        }
        let full = InkMask.setting(nil, on: stroke)
        var transform = stroke.transform
        guard let pageMask = local.copy(using: &transform) else {
            return .init(stroke: stroke, unmasked: nil, pageMask: nil, bounds: .null, rasterBounds: .null, masked: true)
        }
        let fullBounds = full.renderBounds
        let maskBounds = pageMask.boundingBoxOfPath
        return .init(stroke: stroke, unmasked: full, pageMask: pageMask,
                     bounds: fullBounds.intersection(maskBounds),
                     rasterBounds: fullBounds.insetBy(dx: -4, dy: -4).intersection(maskBounds.insetBy(dx: -1, dy: -1)),
                     masked: true)
    }

    static func bounds(_ stroke: PKStroke) -> CGRect { prepare(stroke).bounds }

    static func bounds(_ drawing: PKDrawing) -> CGRect {
        guard drawing.strokes.contains(where: hasMask) else { return drawing.bounds }
        return drawing.strokes.reduce(CGRect.null) { $0.union(bounds($1)) }
    }

    /// Chemin rapide inchangé pour l'encre non découpée. Pour un trait
    /// masqué, on applique explicitement le masque au raster de sa géométrie
    /// intacte, sans rééchantillonner le PKStroke ni modifier ses métadonnées.
    /// Les lots non masqués conservent leur ordre et leur composition native.
    static func image(_ drawing: PKDrawing, rect: CGRect, scale: CGFloat) -> UIImage {
        guard drawing.strokes.contains(where: hasMask) else {
            var result = UIImage()
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                result = drawing.image(from: rect, scale: scale)
            }
            return result
        }
        return image(prepared: drawing.strokes.map(prepare), rect: rect, scale: scale)
    }

    static func image(prepared: [PreparedStroke], rect: CGRect, scale: CGFloat) -> UIImage {
        var result = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            guard prepared.contains(where: { $0.masked }) else {
                result = PKDrawing(strokes: prepared.map(\.stroke)).image(from: rect, scale: scale)
                return
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = false
            result = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
                let cg = context.cgContext
                cg.translateBy(x: -rect.minX, y: -rect.minY)
                var batch: [PKStroke] = []
                func flush() {
                    guard !batch.isEmpty else { return }
                    PKDrawing(strokes: batch).image(from: rect, scale: scale).draw(in: rect)
                    batch.removeAll(keepingCapacity: true)
                }
                for item in prepared {
                    if !item.masked {
                        batch.append(item.stroke)
                        continue
                    }
                    guard let pageMask = item.pageMask, let unmasked = item.unmasked else { continue }
                    let overlap = rect.intersection(item.rasterBounds)
                    guard !overlap.isNull, !overlap.isEmpty else { continue }
                    flush()
                    // Aligner le sous-raster sur la grille du raster parent :
                    // pas de déplacement subpixel ni de jointure supplémentaire.
                    let x0 = floor((overlap.minX - rect.minX) * scale) / scale + rect.minX
                    let y0 = floor((overlap.minY - rect.minY) * scale) / scale + rect.minY
                    let x1 = ceil((overlap.maxX - rect.minX) * scale) / scale + rect.minX
                    let y1 = ceil((overlap.maxY - rect.minY) * scale) / scale + rect.minY
                    let region = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                    guard !region.isEmpty else { continue }
                    cg.saveGState()
                    cg.addPath(pageMask)
                    cg.clip(using: .winding)
                    PKDrawing(strokes: [unmasked]).image(from: region, scale: scale).draw(in: region)
                    cg.restoreGState()
                }
                flush()
            }
        }
        return result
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
        return MaskedInkRaster.bounds(stroke)
    }

    /// Tester la couverture réelle, pas seulement la boîte englobante.
    private static func hits(_ stroke: PKStroke, coverage: CGPath, rect: CGRect) -> Bool {
        if GPenMarkerRenderer.supports(stroke) {
            return GPenMarkerRenderer.geometry(stroke).contains {
                !$0.intersection(coverage, using: .winding).isEmpty
            }
        }
        guard !rect.isNull, !rect.isEmpty else { return false }
        let scale = min(8, 384 / max(rect.width, rect.height))
        guard scale.isFinite, scale > 0 else { return false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: -rect.minX, y: -rect.minY)
            cg.addPath(coverage)
            cg.clip()
            MaskedInkRaster.image(PKDrawing(strokes: [stroke]), rect: rect, scale: scale).draw(in: rect)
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

    /// Cache de bornes exactes limité à un geste de gomme objet. Les traits
    /// survivants sont immuables ; aucun raster ni test de contact sur une
    /// région disjointe. La décision destructive reste le test canonique.
    @MainActor
    final class ObjectIndex {
        private struct Entry {
            let stroke: PKStroke
            let bounds: CGRect
            // La couverture du marqueur est déjà calculée pour ses bornes.
            // La conserver pendant ce geste évite la même intersection et
            // reconstruction de contour à chaque échantillon de gomme.
            let markerPaths: [CGPath]?
        }
        private struct Bucket: Hashable {
            let x: Int
            let y: Int
        }
        private let entries: [Entry]
        private var live: Set<Int>
        private var buckets: [Bucket: [Int]] = [:]
        private var wide: [Int] = []

        // Grille signée en points de page, indépendante du zoom. Une
        // géométrie trop étendue reste dans une liste de repli ; une
        // requête trop étendue reteste les seuls traits encore vivants.
        private static func keys(_ rect: CGRect) -> [Bucket]? {
            guard !rect.isNull, !rect.isEmpty else { return [] }
            let values = [rect.minX, rect.minY, rect.maxX, rect.maxY].map { floor($0 / 128) }
            guard values.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }) else { return nil }
            let x0 = Int(values[0]), y0 = Int(values[1]), x1 = Int(values[2]), y1 = Int(values[3])
            let w = x1 - x0 + 1, h = y1 - y0 + 1
            guard w > 0, h > 0, w <= 256, h <= 256, w * h <= 256 else { return nil }
            return (y0...y1).flatMap { y in (x0...x1).map { x in Bucket(x: x, y: y) } }
        }

        init(_ drawing: PKDrawing) {
            entries = drawing.strokes.map { stroke in
                if GPenMarkerRenderer.supports(stroke) {
                    let paths = GPenMarkerRenderer.geometry(stroke)
                    let bounds = paths.reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
                    return Entry(stroke: stroke, bounds: bounds, markerPaths: paths)
                }
                return Entry(stroke: stroke, bounds: InkEraser.bounds(stroke), markerPaths: nil)
            }
            live = Set(entries.indices)
            // Budget d'index borné : les références supplémentaires
            // retombent sur le chemin large, jamais sur une approximation.
            var budget = 65_536
            for (i, entry) in entries.enumerated() {
                if let keys = Self.keys(entry.bounds), keys.count <= budget {
                    budget -= keys.count
                    for key in keys { buckets[key, default: []].append(i) }
                } else { wide.append(i) }
            }
        }

        func erase(coverage: CGPath) -> PKDrawing? {
            guard !coverage.isEmpty else { return nil }
            let zone = coverage.boundingBoxOfPath
            let candidates: Set<Int>
            if let keys = Self.keys(zone) {
                var ids = Set(wide)
                for key in keys { ids.formUnion(buckets[key] ?? []) }
                candidates = ids.intersection(live)
            } else { candidates = live }
            var removed: Set<Int> = []
            for i in candidates {
                let entry = entries[i]
                let overlap = entry.bounds.intersection(zone)
                guard !overlap.isNull, !overlap.isEmpty else { continue }
                let hit: Bool
                if let paths = entry.markerPaths {
                    hit = paths.contains { !$0.intersection(coverage, using: .winding).isEmpty }
                } else {
                    hit = InkEraser.hits(entry.stroke, coverage: coverage, rect: overlap)
                }
                if hit { removed.insert(i) }
            }
            guard !removed.isEmpty else { return nil }
            live.subtract(removed)
            // L'ordre canonique ne dépend jamais de l'ordre des buckets.
            return PKDrawing(strokes: entries.indices.compactMap { live.contains($0) ? entries[$0].stroke : nil })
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
            // Les bounds sont dérivées de la géométrie intacte et du masque
            // pour les traits natifs, ou de la couverture vectorielle réelle
            // pour GPen Marker. Ne pas inclure les zones vides du masque.
            let overlap = b.intersection(zone)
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
            // Le contour de référence reste celui du trait original, même
            // après une découpe. Transformer le chemin (et non sa bbox)
            // préserve les rotations et les transformations non uniformes.
            let full = bounds(InkMask.setting(nil, on: stroke))
            guard !full.isNull, !full.isEmpty,
                  let outer = CGPath(rect: full.insetBy(dx: -4, dy: -4), transform: nil).copy(using: &inverse) else {
                kept.append(stroke)
                continue
            }
            let previous = priorMask ?? outer
            guard !previous.intersection(localCut, using: .winding).isEmpty else {
                kept.append(stroke)
                continue
            }
            let visible = previous.subtracting(localCut, using: .winding)
            if InkMask.equal(previous, visible) { kept.append(stroke); continue }
            changed = true
            // Le masque peut encore contenir des zones de papier. Supprimer
            // le trait si sa totalité est certainement invisible, sans
            // décider sur un échantillonnage raster de traits très fins.
            if visible.isEmpty ||
                visible.intersection(outer, using: .winding).isEmpty ||
                CGPath(rect: b, transform: nil).subtracting(coverage, using: .winding).isEmpty { continue }
            let edited = InkMask.setting(visible, on: stroke)
            // Comme à la validation d'un nouveau trait GPen T, stabiliser le
            // PKStroke modifié avant le prochain geste. Le test RG-123 rechargeait
            // explicitement le dessin entre gestes ; le canvas, lui, ne le fait pas.
            // Ne sérialiser que le trait touché et conserver les autres intactes.
            let bytes = PKDrawing(strokes: [edited]).dataRepresentation()
            let next: PKStroke
            if let canonical = try? PKDrawing(data: bytes), canonical.strokes.count == 1,
               let restored = canonical.strokes.first,
               InkMask.equal(visible, InkMask.visible(restored)) {
                next = restored
            } else {
                // Une normalisation qui perd/modifie le masque ne peut pas
                // remplacer la découpe géométrique qui vient d'être validée.
                next = edited
            }
            if GPenMarkerRenderer.supports(next), GPenMarkerRenderer.geometry(next).isEmpty { continue }
            kept.append(next)
        }
        return (changed ? PKDrawing(strokes: kept) : drawing, changed)
    }
}
