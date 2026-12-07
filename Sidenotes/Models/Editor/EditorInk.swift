import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Encre

    /// Un trait a été ajouté ou effacé sur la toile d'une page.
    func drawingChanged(_ d: PKDrawing, page: UUID) {
        inks[page] = d
        inkVersion += 1
        thumbnailRevisions.invalidate(page)
        commit()
    }

    /// Largeur à donner à PencilKit pour que le trait natif ait l'épaisseur choisie (la même qu'avec le moteur maison
    /// et que les pastilles d'épaisseur) : PencilKit dessine chaque encre un peu plus large ou plus fine que demandé.
    func nativeWidth(_ w: CGFloat, _ type: PKInk.InkType) -> CGFloat { w / InkCalibration.ratio(type) }

    var pkTool: PKTool {
        switch tool {
        case .pen:
            let type = penStyle.inkType
            let w = min(max(nativeWidth(activePenWidths[penWidthIndex], type), type.validWidthRange.lowerBound), type.validWidthRange.upperBound)
            return PKInkingTool(type, color: UIColor(Color(hex: penColors[penColorIndex])), width: w)
        case .highlighter, .eraser, .lasso, .text, .hand:
            // Les gestes du surligneur et de la gomme sont traités par le coordinateur.
            return PKLassoTool()
        }
    }

    /// Encre du moteur maison : bille (trait régulier), plume (pression et inclinaison),
    /// surligneur à pointe ronde et transparente (comme GoodNotes).
    var engineInk: (type: PKInk.InkType, color: UIColor, width: CGFloat)? {
        switch tool {
        case .pen:
            // Rendu final : encre « stylo » de PencilKit, avec l'épaisseur de chaque point calculée par le moteur
            // (bille régulière, plume selon l'angle, pinceau selon l'appui).
            return (usesGPenT && penStyle == .ballpoint ? .monoline : .pen, UIColor(Color(hex: penColors[penColorIndex])), activePenWidths[penWidthIndex])
        case .highlighter:
            // Surligneur affiché en mode « produit » : couleur bien vive sur le papier, l'encre dessous reste foncée
            // (juste teintée) et parfaitement lisible.
            let color = UIColor(Color(hex: highlighterColors[highlighterColorIndex])).withAlphaComponent(CGFloat(highlighterOpacity))
            return (.monoline, color, highlighterWidths[highlighterWidthIndex])
        default:
            return nil
        }
    }

    /// Double-tap sur l'Apple Pencil.
    func toggleEraser() { tool = (tool == .eraser) ? previousTool : .eraser }
    func switchToPrevious() { let p = previousTool; tool = p }

}
