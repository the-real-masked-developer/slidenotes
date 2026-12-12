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
            let metal = UserDefaults.standard.bool(forKey: "render.metal4.experimental")
            if image != nil {
                do { try await Task.sleep(for: .milliseconds(metal ? 2000 : 700)) }
                catch { return }
            } else if let cached = model.mediaCache.preview(page:pageID,key:model.thumbnailKey(for:pageID)) {
                image = cached
                return
            } else {
                // Laisser le volet apparaître avant de générer ses
                // miniatures non présentes en cache. Un seul réveil.
                do { try await Task.sleep(for: .milliseconds(80)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            let next = await model.thumbnailOptimized(for: pageID)
            guard !Task.isCancelled else { return }
            if let next { image = next }
        }
    }
}

