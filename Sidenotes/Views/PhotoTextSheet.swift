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
                if let warning = photo?.captureWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
                TextEditor(text: $text)
                    .font(.system(size: 16))
                    .padding(.horizontal, 12)
                    .onChange(of: text) { _, v in model.updatePhoto(photoID) { $0.text = v } }
                notesSection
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

    /// Notes en marge : afficher/masquer, régénérer, supprimer une note.
    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Label("Notes en marge", systemImage: "note.text").font(.subheadline.bold())
                Spacer()
                if model.pendingNotes.contains(photoID) {
                    ProgressView()
                } else {
                    Button((photo?.notes.isEmpty ?? true) ? "Générer" : "Régénérer") { model.generateNotes(for: photoID) }
                        .font(.subheadline)
                }
            }
            if let notes = photo?.notes, !notes.isEmpty {
                Toggle("Afficher sous la photo", isOn: Binding(get: { photo?.showNotes ?? true },
                                                              set: { v in model.updatePhoto(photoID) { $0.showNotes = v } }))
                    .font(.footnote)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(notes) { note in
                            DisclosureGroup {
                                Text(SideNoteCard.styled(note.details.isEmpty ? note.text : note.details))
                                    .font(.footnote)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 4)
                            } label: {
                                HStack {
                                    Label(note.kind.title, systemImage: note.kind.icon)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Color(hex: note.kind.colorHex))
                                    Spacer()
                                    Button(role: .destructive) {
                                        model.updatePhoto(photoID) { $0.notes.removeAll { $0.id == note.id } }
                                    } label: { Image(systemName: "trash").font(.footnote) }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
            } else {
                Text("Complément, réexplication, schéma, correction : générés par l'IA en une seule requête. Sur la page : l'essentiel ; ici : le détail complet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func reread() {
        guard let source = photo else { return }
        let url = model.store.paths.photoCropped(model.docID, source.mediaID)
        reading = true
        Task {
            if let cg = UIImage(contentsOfFile: url.path)?.cgImage {
                let t = await TextRecognizer.recognize(cg)
                guard model.photo(photoID)?.mediaID == source.mediaID else { reading = false; return }
                text = t
                model.updatePhoto(photoID) { $0.ocrText = t }
            }
            reading = false
        }
    }
}
