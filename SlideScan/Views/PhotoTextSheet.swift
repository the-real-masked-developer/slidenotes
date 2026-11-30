import SwiftUI

/// Texte reconnu d'une photo de diapo : modifier, afficher/masquer, fusionner les lignes, relire.
struct PhotoTextSheet: View {
    let model: NotebookEditorModel
    let photoID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var reading = false

    private var photo: SlidePhoto? { model.photo(photoID) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $text)
                    .font(.system(size: 16))
                    .padding(.horizontal, 12)
                    .onChange(of: text) { _, v in model.updatePhoto(photoID) { $0.text = v } }
                Divider()
                HStack(spacing: 16) {
                    Toggle(isOn: Binding(get: { photo?.showText ?? true },
                                         set: { v in model.updatePhoto(photoID) { $0.showText = v } })) {
                        Label("Afficher sous la photo", systemImage: "text.below.photo")
                    }
                    .toggleStyle(.button)
                    Spacer()
                    Button { text = TextRecognizer.mergeLines(text) } label: { Image(systemName: "text.alignleft") }
                        .accessibilityLabel("Fusionner les lignes")
                    Button { reread() } label: {
                        if reading { ProgressView() } else { Image(systemName: "text.viewfinder") }
                    }
                    .accessibilityLabel("Relire le texte de la photo")
                }
                .padding(12)
            }
            .navigationTitle("Texte de la diapo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() }.bold() } }
            .onAppear { text = photo?.text ?? "" }
        }
        .presentationDetents([.medium, .large])
    }

    private func reread() {
        let url = model.store.paths.photoCropped(model.docID, photoID)
        reading = true
        Task {
            if let cg = UIImage(contentsOfFile: url.path)?.cgImage {
                let t = await TextRecognizer.recognize(cg)
                text = t
                model.updatePhoto(photoID) { $0.ocrText = t }
            }
            reading = false
        }
    }
}
