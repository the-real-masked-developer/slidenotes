import SwiftUI
import PencilKit

/// Défilement du carnet (pages SwiftUI + une toile PencilKit par page).
final class NotebookScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    private var pagePasteAction: (() -> Void)?

    // Le menu d'édition utilise la chaîne de répondeurs UIKit pour le
    // collage standard : le système reconnaît le geste de l'utilisateur.
    // Ne jamais prendre le focus en dehors d'un menu de page.
    override var canBecomeFirstResponder: Bool { pagePasteAction != nil }

    @discardableResult
    func preparePagePaste(_ action: @escaping () -> Void) -> Bool {
        pagePasteAction = action
        return isFirstResponder || becomeFirstResponder()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return pagePasteAction != nil }
        if pagePasteAction != nil { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard let action = pagePasteAction else { return }
        // Consommer la destination une seule fois ; garder le répondeur
        // pendant la lecture explicitement autorisée du presse-papiers.
        pagePasteAction = nil
        action()
        if isFirstResponder { resignFirstResponder() }
    }

    func clearPagePaste() {
        pagePasteAction = nil
        if isFirstResponder { resignFirstResponder() }
    }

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

