import UIKit
import PencilKit

/// Comparaison du contenu et non de l'identité d'un dessin PencilKit.
/// Deux dessins sans trait représentent toujours la même page vierge.
/// Pour les dessins non vides, le chemin rapide précède la comparaison
/// des octets complets ; jamais d'empreinte approximative pour ignorer un changement.
enum EditorInkEquality {
    static func same(_ a: PKDrawing, _ b: PKDrawing) -> Bool {
        let leftStrokes = a.strokes, rightStrokes = b.strokes
        guard leftStrokes.count == rightStrokes.count else { return false }
        if leftStrokes.isEmpty { return true }
        // Une découpe interne peut laisser les mêmes bounds, points et graines.
        // Ne pas faire confiance à l'égalité rapide de PencilKit pour les masques.
        for (lhs, rhs) in zip(leftStrokes, rightStrokes) {
            switch (lhs.mask, rhs.mask) {
            case (nil, nil): break
            case let (left?, right?):
                guard left.usesEvenOddFillRule == right.usesEvenOddFillRule,
                      CFEqual(left.cgPath, right.cgPath) else { return false }
            default: return false
            }
        }
        if a == b { return true }
        guard a.bounds == b.bounds else { return false }
        return a.dataRepresentation() == b.dataRepresentation()
    }

    /// Les conteneurs PKDrawing reconstruits peuvent différer par leurs
    /// métadonnées internes. Pour les caches dérivés seulement, comparer
    /// les traits et leurs paramètres publics sans créer de PKDrawing.
    /// Les états de rendu opaques nouveaux restent sur le chemin conservateur.
    static func sameRendering<A: Collection, B: Collection>(_ a: A, _ b: B) -> Bool
        where A.Element == PKStroke, B.Element == PKStroke {
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { pair in sameRenderingStroke(pair.0, pair.1) }
    }

    private static func sameRenderingStroke(_ lhs: PKStroke, _ rhs: PKStroke) -> Bool {
        guard lhs.ink.inkType == rhs.ink.inkType, lhs.ink.color == rhs.ink.color,
              lhs.transform == rhs.transform, lhs.randomSeed == rhs.randomSeed,
              lhs.path.creationDate == rhs.path.creationDate, lhs.path.count == rhs.path.count else { return false }
        switch (lhs.mask, rhs.mask) {
        case (nil, nil): break
        case let (left?, right?):
            guard left.usesEvenOddFillRule == right.usesEvenOddFillRule,
                  CFEqual(left.cgPath, right.cgPath) else { return false }
        default: return false
        }
        if #available(iOS 27.0, macCatalyst 27.0, *) {
            // Le rendu groupé et les métadonnées opaques ne peuvent être
            // approximés. Recalculer en cas de doute.
            guard lhs.renderGroupID == nil, rhs.renderGroupID == nil,
                  lhs.renderState == nil, rhs.renderState == nil else { return false }
        }
        for (left, right) in zip(lhs.path, rhs.path) {
            guard left.location == right.location, left.timeOffset == right.timeOffset,
                  left.size == right.size, left.opacity == right.opacity,
                  left.force == right.force, left.azimuth == right.azimuth,
                  left.altitude == right.altitude, left.secondaryScale == right.secondaryScale else { return false }
            if #available(iOS 26.0, macCatalyst 26.0, *) {
                guard left.threshold == right.threshold else { return false }
            }
            if #available(iOS 27.0, macCatalyst 27.0, *) {
                guard left.lateralJitter == right.lateralJitter else { return false }
            }
        }
        return true
    }
}
