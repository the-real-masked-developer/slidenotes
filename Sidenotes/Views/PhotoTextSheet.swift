import SwiftUI

/// Texte reconnu d'une photo de diapo : modifier, afficher/masquer, fusionner les lignes, relire.
struct PhotoTextSheet: View {
    let model: NotebookEditorModel
    let photoID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var reading = false
    @State private var showSources = false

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
                if let photo, photo.retainedMediaIDs.count > 1 {
                    Button { showSources = true } label: {
                        Label("Clichés sources (\(photo.retainedMediaIDs.count))", systemImage: "photo.stack")
                            .font(.subheadline)
                    }.padding(8)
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
            .sheet(isPresented: $showSources) {
                if let photo {
                    CourseSourceGallery(paths: model.store.paths, docID: model.docID, media: photo.retainedMediaIDs, active: photo.mediaID)
                }
            }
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


/// Consultation des preuves originales ; aucun recadrage ou remplacement ici.
private struct CourseSourceGallery: View {
    let paths: LibraryPaths
    let docID: UUID
    let media: [UUID]
    let active: UUID
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(media.enumerated()), id: \.element) { index, id in
                    NavigationLink {
                        CourseSourcePreview(url: paths.photoOriginal(docID,id), label: "Cliché \(index+1)")
                    } label: {
                        Label("Cliché \(index+1)" + (id == active ? " · source active" : ""), systemImage: "photo")
                    }
                }
            }
            .navigationTitle("Originaux")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}
private struct CourseSourcePreview: View {
    let url: URL
    let label: String
    @State private var image: UIImage?
    @State private var loaded = false
    var body: some View {
        ScrollView {
            if let image { Image(uiImage: image).resizable().scaledToFit().padding() }
            else if loaded { Text("Original indisponible : réessaie après synchronisation.").padding() }
            else { ProgressView().padding() }
        }
        .navigationTitle(label)
        .task {
            image = await ThumbnailCache.load(url: url, key: "course-source-"+url.path, maxPixel: 1600)
            loaded = true
        }
    }
}
