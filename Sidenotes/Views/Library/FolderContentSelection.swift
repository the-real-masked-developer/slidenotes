import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension FolderContentView {
    // MARK: Sélection multiple

    var itemMenuLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Theme.ink)
            .frame(width: 30, height: 30)
            .background(.white.opacity(0.92), in: Circle())
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            .padding(6)
            .contentShape(Rectangle())
            .accessibilityLabel("Options")
    }

    func checkmark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 24, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(on ? Color.white : Color.white, on ? Color.indigo : Color.black.opacity(0.25))
            .padding(6)
            .transition(.scale.combined(with: .opacity))
    }

    func selectSweep(from: CGPoint, to: CGPoint) {
        guard dragItem == nil else { return }
        let hits = Set(sweepFrames.compactMap { id, rect in
            SweepMath.crosses(rect.insetBy(dx: -4, dy: -4), from: from, to: to) ? id : nil
        })
        let d = hits.intersection(Set(docs.map(\.id))).subtracting(selectedDocs)
        let f = hits.intersection(Set(subfolders.map(\.id))).subtracting(selectedFolders)
        guard !d.isEmpty || !f.isEmpty else { return }
        if !selecting { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        selecting = true
        selectedDocs.formUnion(d)
        selectedFolders.formUnion(f)
    }

    func beginSelection(doc: UUID? = nil, folder: UUID? = nil) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(Motion.snappy) {
            selecting = true
            if let doc { selectedDocs.insert(doc) }
            if let folder { selectedFolders.insert(folder) }
        }
    }

    func toggle(doc: UUID) {
        withAnimation(Motion.snappy) { if selectedDocs.contains(doc) { selectedDocs.remove(doc) } else { selectedDocs.insert(doc) } }
    }

    func toggle(folder: UUID) {
        withAnimation(Motion.snappy) { if selectedFolders.contains(folder) { selectedFolders.remove(folder) } else { selectedFolders.insert(folder) } }
    }

    func endSelection() {
        suppressTapUntil = .distantPast
        liftedID = nil
        withAnimation(Motion.snappy) { selecting = false; selectedDocs = []; selectedFolders = [] }
    }

    var selectionBar: some View {
        let count = selectedDocs.count + selectedFolders.count
        return HStack(spacing: 6) {
            Button("Annuler") { endSelection() }
                .padding(.horizontal, 12)
            Divider().frame(height: 24)
            Button("Tout") {
                withAnimation(Motion.snappy) {
                    selectedDocs = Set(docs.map(\.id)); selectedFolders = Set(subfolders.map(\.id))
                }
            }
            .padding(.horizontal, 10)
            Text("\(count) sélectionné\(count > 1 ? "s" : "")").font(.subheadline.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 8)
            Button { movingSelection = true } label: { Label("Déplacer", systemImage: "folder") }
                .disabled(count == 0)
                .padding(.horizontal, 10)
            Button(role: .destructive) { confirmDeleteSelection = true } label: { Label("Supprimer", systemImage: "trash") }
                .disabled(count == 0)
                .padding(.horizontal, 10)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.vertical, 12).padding(.horizontal, 8)
        .glassCapsule(interactive: true)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    func folderMenu(_ f: LibraryFolder) -> some View {
        Button(f.favorite == true ? "Retirer des favoris" : "Ajouter aux favoris",
               systemImage: f.favorite == true ? "heart.slash" : "heart") {
            store.setFolderFavorite(!(f.favorite ?? false), for: f.id)
        }
        Button("Nouveau carnet dans ce dossier", systemImage: "book.closed") { newNotebookRequest = NewNotebookRequest(folder: f) }
        Button("Nouveau cours avec diapos dans ce dossier", systemImage: "rectangle.split.2x1") { newNotebookRequest = NewNotebookRequest(asCourse: true, folder: f) }
        Button("Nouveau sous-dossier", systemImage: "folder.badge.plus") {
            editingFolder = LibraryFolder(name: "", parentID: f.id)
        }
        Button("Modifier (nom, couleur, icône)", systemImage: "paintbrush") { editingFolder = f }
        Button("Déplacer…", systemImage: "folder") { moving = MoveItem(id: f.id, kind: .folder) }
        Button("Supprimer le dossier", systemImage: "trash", role: .destructive) { deleteFolderID = f.id }
    }

    /// Favoris : carnets et dossiers épinglés en haut de l'accueil.
    @ViewBuilder
    var favoritesRow: some View {
        let favDocs = store.favoriteDocuments
        let favFolders = store.favoriteFolders
        if !favDocs.isEmpty || !favFolders.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Favoris", systemImage: "heart.fill")
                    .font(.headline).foregroundStyle(.primary)
                    .symbolRenderingMode(.monochrome)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(favFolders) { f in
                            Button { path.append(.folder(f.id)) } label: {
                                FolderTile(folder: f, count: store.subfolders(of: f.id).count + store.documents(in: f.id).count)
                                    .frame(width: 110)
                            }
                            .buttonStyle(PressStyle())
                            .contextMenu {
                                Button("Retirer des favoris", systemImage: "heart.slash") { store.setFolderFavorite(false, for: f.id) }
                            }
                        }
                        ForEach(favDocs) { doc in
                            Button { path.append(.notebook(doc.id)) } label: {
                                NotebookCover(doc: doc).frame(width: 110)
                            }
                            .buttonStyle(PressStyle())
                            .contextMenu { menu(for: doc) }
                        }
                    }
                    .padding(.vertical, 6)
                }
                Divider().padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    @ViewBuilder
    func menu(for doc: ScanDocument) -> some View {
        Button(doc.favorite == true ? "Retirer des favoris" : "Ajouter aux favoris",
               systemImage: doc.favorite == true ? "heart.slash" : "heart") {
            store.setFavorite(!(doc.favorite ?? false), for: doc.id)
        }
        if !Platform.isMac, doc.lectureTemplate != nil {
            Button("Photographier dans ce carnet", systemImage: "camera") { PhotoMode.shared.start(doc.id) }
        }
        Button("Renommer", systemImage: "pencil") { renameText = doc.title; renameID = doc.id }
        Button("Personnaliser la couverture…", systemImage: "paintpalette") { coverEditing = CoverEditTarget(id: doc.id) }
        Button("Déplacer…", systemImage: "folder") { moving = MoveItem(id: doc.id, kind: .document) }
        Button("Mettre à la corbeille", systemImage: "trash", role: .destructive) { deleteDocID = doc.id }
    }

    var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "book.closed").font(.system(size: 48, weight: .light)).foregroundStyle(.indigo)
                .symbolEffect(.pulse, options: .repeat(3))
            Text("Aucun carnet").font(.title3.bold())
            Text("Crée un carnet par cours, puis scanne\nles diapos et écris directement dessus.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Nouveau cours avec diapos", systemImage: "rectangle.split.2x1") { newNotebookRequest = NewNotebookRequest(asCourse: true) }
                .font(.subheadline.weight(.semibold))
            Button("Restaurer une sauvegarde", systemImage: "arrow.counterclockwise.icloud") { importIsPDF = false; showImporter = true }
                .font(.subheadline)
        }
        .padding(32)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .frame(maxHeight: .infinity)
    }
}
