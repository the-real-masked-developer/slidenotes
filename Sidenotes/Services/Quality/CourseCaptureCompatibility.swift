import Foundation

/// Activation volontaire distincte de la mise à jour de la caméra.
/// RG-147/148 : la migration d'un carnet vers v7 doit être autorisée avant
/// d'activer la révision après insertion et la fusion de vues. En attendant,
/// le meilleur cliché est sélectionné avant insertion, sans format nouveau.
enum CourseCaptureCompatibility {
    static let canGenerateMediaRevisions = false
    static let canGenerateComposites = false
}
