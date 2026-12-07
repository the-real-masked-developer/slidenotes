import SwiftUI
import PencilKit

/// Défilement du carnet (pages SwiftUI + une toile PencilKit par page).
final class NotebookScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Toile d'encre d'une page : ne contient que l'encre de cette page (ajouter un trait reste rapide,
/// même dans un très gros carnet). Elle ne défile pas : le défilement et le zoom sont ceux du carnet.
final class PageInkView: PKCanvasView {
    var pageID = UUID()
    var strokeCount = 0
    /// Couche de capture (stabilisation > 0 %) : PencilKit y enregistre le trait, presque invisible ;
    /// le trait est ensuite lissé puis posé sur la toile de la page.
    var isCapture = false
}

