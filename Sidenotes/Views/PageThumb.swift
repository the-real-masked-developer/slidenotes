import SwiftUI
import UIKit

struct PageThumb: View {
    let model: NotebookEditorModel
    let pageID: UUID
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() }
        }
        .task(id: model.thumbnailKey(for: pageID)) {
            // Petite attente : pendant l'écriture, les miniatures ne se recalculent pas à chaque trait.
            if image != nil { try? await Task.sleep(for: .milliseconds(700)) }
            guard !Task.isCancelled else { return }
            image = model.thumbnail(for: pageID)
        }
    }
}

