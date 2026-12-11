import SwiftUI
import PencilKit


/// Les images au premier plan masquent même l'encre, selon leur alpha réel.
struct PageFrontImagesView: View {
    let model: NotebookEditorModel
    let pageID: UUID
    var body: some View {
        let c = model.content(for: pageID)
        PageObjectsLayer(content: c, plane: 2)
            .allowsHitTesting(false)
    }
}

/// Les poignées et commandes ne sont pas un objet : elles restent au-dessus
/// de tous les plans, y compris le UITextView et les images au premier plan.
struct PageSelectionChrome: View {
    let model: NotebookEditorModel
    let pageID: UUID
    var experimentalMetal = false
    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.tool == .lasso || model.selection(on: pageID) != nil {
                SelectionLayer(model: model, pageID: pageID, experimentalMetal: experimentalMetal)
            } else {
                Color.clear.allowsHitTesting(false)
            }
            if let frame = model.directInsertionFrame(on: pageID) {
                RoundedRectangle(cornerRadius: 4).stroke(Theme.ink, lineWidth: 2)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .allowsHitTesting(false)
            }
        }
    }
}
