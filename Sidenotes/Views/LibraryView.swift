import SwiftUI
import PDFKit
import UniformTypeIdentifiers

enum LibraryRoute: Hashable {
    case folder(UUID), notebook(UUID), trash
}

/// Bibliothèque : dossiers (icône personnalisable), carnets, corbeille.
struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @State private var path: [LibraryRoute] = []
    @Namespace private var zoom
    private var storage: StorageManager { StorageManager.shared }

    var body: some View {
        let showSetup = storage.isFirstLaunch || storage.needsReconnect
        NavigationStack(path: $path) {
            FolderContentView(folderID: nil, path: $path, zoom: zoom)
                .navigationDestination(for: LibraryRoute.self) { route in
                    switch route {
                    case .folder(let id): FolderContentView(folderID: id, path: $path, zoom: zoom)
                    case .notebook(let id): NotebookEditorView(docID: id).zoomDestination(id, in: zoom)
                    case .trash: TrashView()
                    }
                }
        }
        // Écran d'installation affiché par-dessus (et non dans une feuille) : sur iPad, ouvrir l'explorateur
        // de fichiers depuis une feuille qui se ferme ensuite faisait planter l'app.
        .overlay {
            if showSetup {
                StorageSetupView().environment(store)
                    .background(AppBackground())
                    .transition(.opacity)
            }
        }
        .animation(Motion.gentle, value: showSetup)
    }
}

struct FolderContentView: View {
    let folderID: UUID?
    @Binding var path: [LibraryRoute]
    var zoom: Namespace.ID
    @Environment(LibraryStore.self) private var store
    @State private var showNewNotebook = false
    @State private var editingFolder: LibraryFolder?
    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var deleteDocID: UUID?
    @State private var deleteFolderID: UUID?
    @State private var moving: MoveItem?
    @State private var coverEditing: CoverEditTarget?
    @State private var showSettings = false
    @State private var dataFolderPurpose: DataFolderPurpose?
    @State private var pendingDataFolderPurpose: DataFolderPurpose?
    @State private var pickedDataFolder: URL?
    @State private var dataFolderError: String?
    @State private var showImporter = false
    @State private var newNotebookIn: LibraryFolder?
    @State private var showFlashcardsHub = false
    // Sélection multiple (appui long)
    @State private var selecting = false
    @State private var selectedDocs: Set<UUID> = []
    @State private var selectedFolders: Set<UUID> = []
    @State private var suppressTap = false
    @State private var confirmDeleteSelection = false
    @State private var movingSelection = false
    @State private var showPDFImporter = false
    @State private var pdfToImport: PDFImportItem?

    struct MoveItem: Identifiable {
        enum Kind { case document, folder }
        let id: UUID
        let kind: Kind
    }

    static var coverColors: [String] { Swatches.covers }
    static var coverNames: [String] { Swatches.coverNames }
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 20)]

    private var folder: LibraryFolder? { folderID.flatMap { store.folder(id: $0) } }
    private var subfolders: [LibraryFolder] { store.subfolders(of: folderID) }
    private var docs: [ScanDocument] { store.documents(in: folderID) }

    var body: some View {
        ZStack(alignment: .bottom) {
            AppBackground()
                // Sélecteur PDF posé ici : deux sélecteurs de fichiers sur la même vue ne fonctionnent pas.
                .fileImporter(isPresented: $showPDFImporter, allowedContentTypes: [.pdf]) { result in
                    guard case .success(let url) = result else { return }
                    // Copie locale : l'accès au fichier choisi ne dure pas jusqu'à la validation.
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
                    if (try? FileManager.default.copyItem(at: url, to: tmp)) != nil {
                        pdfToImport = PDFImportItem(url: tmp, name: url.deletingPathExtension().lastPathComponent)
                    }
                }
            if subfolders.isEmpty && docs.isEmpty && folderID == nil && store.trashedDocuments.isEmpty {
                emptyState
            } else {
                ScrollView {
                    if folderID == nil { favoritesRow }
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(Array(subfolders.enumerated()), id: \.element.id) { n, f in
                            Button {
                                if suppressTap { suppressTap = false; return }
                                if selecting { toggle(folder: f.id) } else { path.append(.folder(f.id)) }
                            } label: {
                                FolderTile(folder: f, count: store.subfolders(of: f.id).count + store.documents(in: f.id).count)
                                    .overlay(alignment: .topLeading) { if selecting { checkmark(selectedFolders.contains(f.id)) } }
                            }
                            .buttonStyle(PressStyle())
                            .overlay(alignment: .topTrailing) {
                                if !selecting { Menu { folderMenu(f) } label: { itemMenuLabel } }
                            }
                            // Appui long : sélection multiple (supprimer, déplacer).
                            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                suppressTap = true
                                beginSelection(folder: f.id)
                            })
                            .staggeredAppear(n)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                        ForEach(Array(docs.enumerated()), id: \.element.id) { n, doc in
                            Button {
                                if suppressTap { suppressTap = false; return }
                                if selecting { toggle(doc: doc.id) } else { path.append(.notebook(doc.id)) }
                            } label: {
                                NotebookCover(doc: doc).zoomSource(doc.id, in: zoom)
                                    .overlay(alignment: .topLeading) { if selecting { checkmark(selectedDocs.contains(doc.id)) } }
                            }
                            .buttonStyle(PressStyle())
                            .overlay(alignment: .topTrailing) {
                                if !selecting { Menu { menu(for: doc) } label: { itemMenuLabel } }
                            }
                            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                suppressTap = true
                                beginSelection(doc: doc.id)
                            })
                            .staggeredAppear(subfolders.count + n)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                        if folderID == nil, !store.trashedDocuments.isEmpty {
                            Button { path.append(.trash) } label: { TrashTile(count: store.trashedDocuments.count) }
                                .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 110)
                    .animation(Motion.snappy, value: docs.map(\.id))
                    .animation(Motion.snappy, value: subfolders.map(\.id))
                }
                .refreshable { store.load() }
            }

            if selecting {
                selectionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Button { showNewNotebook = true } label: {
                    Label("Nouveau carnet", systemImage: "plus")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 28).padding(.vertical, 16)
                }
                .buttonStyle(PressStyle())
                .glassCapsule(tint: .indigo, interactive: true)
                .padding(.bottom, 12)
            }
        }
        .navigationTitle(folder?.name ?? "Mes carnets")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // Accès directs, sans passer par un menu.
                Button { editingFolder = LibraryFolder(name: "", parentID: folderID) } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .accessibilityLabel(folderID == nil ? "Nouveau dossier" : "Nouveau sous-dossier")
                Button { showPDFImporter = true } label: { Image(systemName: "arrow.down.doc") }
                    .accessibilityLabel("Importer un PDF")
                Button { showFlashcardsHub = true } label: { Image(systemName: "rectangle.on.rectangle.angled") }
                    .accessibilityLabel("Flashcards")
                Menu {
                    Button("Nouveau carnet", systemImage: "book.closed") { showNewNotebook = true }
                    Button("Importer un carnet (.sidenotes)", systemImage: "square.and.arrow.down") { showImporter = true }
                } label: { Image(systemName: "plus.circle") }
                if folderID == nil {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .overlay(alignment: .topTrailing) {
                                if AppUpdater.shared.availableVersion != nil {
                                    Circle().fill(.indigo).frame(width: 8, height: 8)
                                        .offset(x: 4, y: -3)
                                }
                            }
                    }
                    .accessibilityLabel(AppUpdater.shared.availableVersion == nil ? "Réglages" : "Réglages, mise à jour disponible")
                }
            }
        }
        .sheet(isPresented: $showNewNotebook) {
            NewNotebookSheet(folderID: folderID) { id in
                showNewNotebook = false
                path.append(.notebook(id))
            }
            .environment(store)
        }
        .sheet(item: $editingFolder) { f in FolderEditor(folder: f).environment(store) }
        .sheet(item: $pdfToImport) { item in
            PDFImportSheet(item: item, folderID: folderID) { id in
                pdfToImport = nil
                path.append(.notebook(id))
            }
            .environment(store)
        }
        .sheet(item: $newNotebookIn) { f in
            NewNotebookSheet(folderID: f.id) { id in
                newNotebookIn = nil
                path.append(.folder(f.id))
                path.append(.notebook(id))
            }
            .environment(store)
        }
        .sheet(item: $moving) { item in MoveSheet(item: item).environment(store) }
        .sheet(item: $coverEditing) { t in CoverCustomizer(docID: t.id).environment(store) }
        .sheet(isPresented: $movingSelection, onDismiss: { endSelection() }) {
            MoveSheet(items: selectedFolders.map { MoveItem(id: $0, kind: .folder) } + selectedDocs.map { MoveItem(id: $0, kind: .document) })
                .environment(store)
        }
        .alert("Supprimer \(selectedDocs.count + selectedFolders.count) élément\(selectedDocs.count + selectedFolders.count > 1 ? "s" : "") ?",
               isPresented: $confirmDeleteSelection) {
            Button("Annuler", role: .cancel) {}
            Button("Supprimer", role: .destructive) {
                for id in selectedDocs { store.deleteDocument(id) }
                for id in selectedFolders { store.deleteFolder(id) }
                endSelection()
            }
        } message: {
            Text("Les carnets vont à la corbeille (\(LibraryStore.trashDays) jours pour les restaurer). Le contenu des dossiers supprimés remonte d'un niveau.")
        }
        .animation(Motion.snappy, value: selecting)
        .sheet(isPresented: $showFlashcardsHub) { FlashcardsHub().environment(store) }
        .sheet(isPresented: $showSettings, onDismiss: {
            if let purpose = pendingDataFolderPurpose {
                Task { @MainActor in dataFolderPurpose = purpose }
            }
        }) {
            SettingsView(chooseDataFolder: { purpose in
                pendingDataFolderPurpose = purpose
                showSettings = false
            }, storageError: $dataFolderError).environment(store)
        }
        .sheet(item: $dataFolderPurpose, onDismiss: {
            let purpose = pendingDataFolderPurpose
            pendingDataFolderPurpose = nil
            let url = pickedDataFolder
            pickedDataFolder = nil
            if let url {
                defer { url.stopAccessingSecurityScopedResource() }
                do {
                    if purpose == .library { try store.moveLibrary(to: url) }
                    else if purpose == .backup { try BackupManager.shared.setExternalFolder(url) }
                    dataFolderError = nil
                } catch { dataFolderError = error.localizedDescription }
            }
            Task { @MainActor in showSettings = true }
        }) { _ in
            DataFolderPicker { url in
                if let url, pickedDataFolder == nil {
                    if url.startAccessingSecurityScopedResource() { pickedDataFolder = url }
                    else { dataFolderError = "Le dossier choisi n'est pas accessible." }
                }
                dataFolderPurpose = nil
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.sidenotes]) { result in
            do {
                let url = try result.get()
                let id = try store.importNotebook(from: url)
                store.moveDocument(id, to: folderID)
                path.append(.notebook(id))
            } catch { store.reportError("Import du carnet impossible : " + error.localizedDescription) }
        }
        .alert("Renommer", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
            TextField("Titre", text: $renameText)
            Button("Annuler", role: .cancel) {}
            Button("OK") { if let id = renameID { store.rename(id, to: renameText) } }
        }
        .alert("Mettre ce carnet à la corbeille ?",
               isPresented: Binding(get: { deleteDocID != nil }, set: { if !$0 { deleteDocID = nil } })) {
            Button("Annuler", role: .cancel) {}
            Button("Mettre à la corbeille", role: .destructive) { if let id = deleteDocID { store.deleteDocument(id) } }
        } message: {
            Text("Tu pourras le restaurer pendant \(LibraryStore.trashDays) jours.")
        }
        .alert("Supprimer ce dossier ?",
               isPresented: Binding(get: { deleteFolderID != nil }, set: { if !$0 { deleteFolderID = nil } })) {
            Button("Annuler", role: .cancel) {}
            Button("Supprimer le dossier", role: .destructive) { if let id = deleteFolderID { store.deleteFolder(id) } }
        } message: {
            Text("Son contenu n'est pas supprimé : il remonte d'un niveau.")
        }
    }

    // MARK: Sélection multiple

    private var itemMenuLabel: some View {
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

    private func checkmark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 24, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(on ? Color.white : Color.white, on ? Color.indigo : Color.black.opacity(0.25))
            .padding(6)
            .transition(.scale.combined(with: .opacity))
    }

    private func beginSelection(doc: UUID? = nil, folder: UUID? = nil) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(Motion.snappy) {
            selecting = true
            if let doc { selectedDocs.insert(doc) }
            if let folder { selectedFolders.insert(folder) }
        }
    }

    private func toggle(doc: UUID) {
        withAnimation(Motion.snappy) { if selectedDocs.contains(doc) { selectedDocs.remove(doc) } else { selectedDocs.insert(doc) } }
    }

    private func toggle(folder: UUID) {
        withAnimation(Motion.snappy) { if selectedFolders.contains(folder) { selectedFolders.remove(folder) } else { selectedFolders.insert(folder) } }
    }

    private func endSelection() {
        withAnimation(Motion.snappy) { selecting = false; selectedDocs = []; selectedFolders = [] }
    }

    private var selectionBar: some View {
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
    private func folderMenu(_ f: LibraryFolder) -> some View {
        Button(f.favorite == true ? "Retirer des favoris" : "Ajouter aux favoris",
               systemImage: f.favorite == true ? "star.slash" : "star") {
            store.setFolderFavorite(!(f.favorite ?? false), for: f.id)
        }
        Button("Nouveau carnet dans ce dossier", systemImage: "book.closed") { newNotebookIn = f }
        Button("Nouveau sous-dossier", systemImage: "folder.badge.plus") {
            editingFolder = LibraryFolder(name: "", parentID: f.id)
        }
        Button("Modifier (nom, couleur, icône)", systemImage: "paintbrush") { editingFolder = f }
        Button("Déplacer…", systemImage: "folder") { moving = MoveItem(id: f.id, kind: .folder) }
        Button("Supprimer le dossier", systemImage: "trash", role: .destructive) { deleteFolderID = f.id }
    }

    /// Favoris : carnets et dossiers épinglés en haut de l'accueil.
    @ViewBuilder
    private var favoritesRow: some View {
        let favDocs = store.favoriteDocuments
        let favFolders = store.favoriteFolders
        if !favDocs.isEmpty || !favFolders.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Favoris", systemImage: "star.fill")
                    .font(.headline).foregroundStyle(.primary)
                    .symbolRenderingMode(.multicolor)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(favFolders) { f in
                            Button { path.append(.folder(f.id)) } label: {
                                FolderTile(folder: f, count: store.subfolders(of: f.id).count + store.documents(in: f.id).count)
                                    .frame(width: 110)
                            }
                            .buttonStyle(PressStyle())
                            .contextMenu {
                                Button("Retirer des favoris", systemImage: "star.slash") { store.setFolderFavorite(false, for: f.id) }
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
    private func menu(for doc: ScanDocument) -> some View {
        Button(doc.favorite == true ? "Retirer des favoris" : "Ajouter aux favoris",
               systemImage: doc.favorite == true ? "star.slash" : "star") {
            store.setFavorite(!(doc.favorite ?? false), for: doc.id)
        }
        Button("Renommer", systemImage: "pencil") { renameText = doc.title; renameID = doc.id }
        Button("Personnaliser la couverture…", systemImage: "paintpalette") { coverEditing = CoverEditTarget(id: doc.id) }
        Button("Déplacer…", systemImage: "folder") { moving = MoveItem(id: doc.id, kind: .document) }
        Button("Mettre à la corbeille", systemImage: "trash", role: .destructive) { deleteDocID = doc.id }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "book.closed").font(.system(size: 48, weight: .light)).foregroundStyle(.indigo)
                .symbolEffect(.pulse, options: .repeat(3))
            Text("Aucun carnet").font(.title3.bold())
            Text("Crée un carnet par cours, puis scanne\nles diapos et écris directement dessus.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Restaurer une sauvegarde", systemImage: "arrow.counterclockwise.icloud") { showImporter = true }
                .font(.subheadline)
        }
        .padding(32)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Tuiles

/// Icône de dossier avec symbole ou emoji au centre.
struct FolderIcon: View {
    let folder: LibraryFolder
    var body: some View {
        let color = Color(hex: folder.colorHex)
        ZStack {
            Image(systemName: "folder.fill")
                .resizable().scaledToFit()
                .foregroundStyle(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
            GeometryReader { g in
                Group {
                    if folder.iconIsEmoji {
                        Text(folder.icon).font(.system(size: g.size.width * 0.3))
                    } else {
                        FolderGlyph(name: folder.icon)
                            .fontWeight(.semibold)
                            .foregroundStyle(.white.opacity(0.95))
                            .frame(width: g.size.width * 0.3, height: g.size.width * 0.3)
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
                .offset(y: g.size.height * 0.06)
            }
        }
    }
}

private struct FolderTile: View {
    let folder: LibraryFolder
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FolderIcon(folder: folder)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    if folder.favorite == true {
                        Image(systemName: "star.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(.yellow)
                            .padding(5).background(.black.opacity(0.25), in: Circle()).padding(4)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(count) élément\(count > 1 ? "s" : "")").font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
    }
}

private struct TrashTile: View {
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.gray.opacity(0.12))
                Image(systemName: "trash").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            VStack(alignment: .leading, spacing: 2) {
                Text("Corbeille").font(.subheadline.weight(.semibold))
                Text("\(count) carnet\(count > 1 ? "s" : "")").font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
    }
}

/// Couverture de carnet : couleur, aperçu de la 1re diapo, titre.
struct NotebookCover: View {
    @Environment(LibraryStore.self) private var store
    let doc: ScanDocument

    /// Première diapo du carnet (photo posée sur une page, ou ancienne page-diapo).
    private var coverThumbnail: URL? {
        for s in doc.slides {
            if let p = s.photos.first { return store.paths.photoCropped(doc.id, p.id) }
            if s.hasPhoto { return store.croppedURL(doc.id, s.id) }
        }
        return nil
    }

    var body: some View {
        let color = Color(hex: doc.coverHex ?? FolderContentView.coverColors[0])
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
                HStack(spacing: 0) {
                    Rectangle().fill(.black.opacity(0.18)).frame(width: 10)
                    Spacer()
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(spacing: 10) {
                    if let url = coverThumbnail {
                        SlideThumbnail(url: url, key: url.lastPathComponent)
                            .aspectRatio(16 / 10, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                    }
                    Text(doc.title)
                        .font(doc.coverFont == nil ? .system(size: 13, weight: .semibold) : NoteFonts.font(doc.coverFont, size: 13, bold: true))
                        .foregroundStyle(.black.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.leading, 20).padding(.trailing, 12)
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
            .overlay(alignment: .topLeading) {
                if doc.favorite == true {
                    Image(systemName: "star.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(.yellow)
                        .padding(5).background(.black.opacity(0.25), in: Circle()).padding(6)
                        .transition(.scale.combined(with: .opacity))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(doc.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(doc.slides.count) page\(doc.slides.count > 1 ? "s" : "") · \(doc.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .foregroundStyle(.primary)
        }
    }
}

// MARK: - Nouveau carnet

struct NewNotebookSheet: View {
    let folderID: UUID?
    let onCreate: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var cover = true
    @State private var coverHex = FolderContentView.coverColors[0]
    @State private var paper: PaperStyle = .defaultStyle
    @State private var tone: PaperTone = .defaultTone
    @State private var coverFont: String = "system-serif"
    @State private var coverStyle: CoverStyle = .classic
    @State private var landscape = false
    @State private var horizontal = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    preview
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Titre", systemImage: "character.cursor.ibeam").font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
                        TextField("ex. : Droit constitutionnel", text: $title)
                            .font(.title3)
                            .padding(12)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.ink.opacity(0.15)))
                    }
                    card {
                        Toggle(isOn: $cover.animation(Motion.snappy)) {
                            Label("Page de couverture", systemImage: "book.closed.fill").font(.subheadline.weight(.bold))
                        }
                        .tint(Theme.lavenderDeep)
                        CoverColorPicker(hex: $coverHex)
                        if cover {
                            CoverStylePicker(style: $coverStyle, title: title, hex: coverHex, font: coverFont)
                            CoverFontPicker(font: $coverFont)
                        }
                        Text("La couleur sert aussi pour la tuile du carnet dans la bibliothèque.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    card {
                        PaperTypePicker(style: $paper, tone: tone)
                        PaperTonePicker(tone: $tone)
                        LayoutPickers(landscape: $landscape, horizontal: $horizontal)
                    }
                }
                .padding(20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle("Nouveau carnet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Créer") {
                        let doc = store.createDocument(title: title, cover: cover, coverHex: coverHex,
                                                       paper: paper, tone: tone, folderID: folderID,
                                                       coverFont: coverFont, landscape: landscape, horizontal: horizontal)
                        if cover { store.setCoverStyle(coverStyle.rawValue, for: doc.id) }
                        onCreate(doc.id)
                    }
                    .bold()
                }
            }
        }
        .tint(Theme.ink)
        .presentationDetents([.large])
        .presentationCornerRadius(28)
        .modifier(PageSizedSheet())
    }

    /// Aperçu en direct : couverture + première page, dans l'orientation choisie.
    private var preview: some View {
        let w: CGFloat = landscape ? 190 : 140
        let pageH = landscape ? PageMetrics.width : PageMetrics.minHeight
        let pageW = landscape ? PageMetrics.minHeight : PageMetrics.width
        let s = w / pageW
        return HStack(spacing: 18) {
            Spacer(minLength: 0)
            if cover {
                CoverPageView(cover: CoverInfo(title: title.isEmpty ? "Mon cours" : title, colorHex: coverHex, date: .now,
                                               font: coverFont, style: coverStyle.rawValue), tone: tone)
                    .scaleEffect(140 / PageMetrics.width).frame(width: 140, height: 140 * PageMetrics.minHeight / PageMetrics.width)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                    .transition(.scale.combined(with: .opacity))
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Color(hex: coverHex)).frame(width: 40, height: 140 * 1.41)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            }
            PaperBackground(style: paper, tone: tone)
                .frame(width: pageW, height: pageH)
                .scaleEffect(s).frame(width: w, height: pageH * s)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            Spacer(minLength: 0)
        }
        .frame(height: 210)
        .animation(Motion.snappy, value: landscape)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 18) { content() }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Sur iPad, une grande fenêtre (format page) plutôt que la petite fiche par défaut.
struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.presentationSizing(.page) } else { content }
    }
}

// MARK: - Dossiers

struct FolderEditor: View {
    @State var folder: LibraryFolder
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var emoji = ""

    static var colors: [String] { Swatches.covers }
    static let symbols = ["book.closed.fill", "books.vertical.fill", "graduationcap.fill", "text.book.closed.fill",
                          "function", "sum", "x.squareroot", "percent", "atom", "flask.fill", "testtube.2",
                          "leaf.fill", "globe.europe.africa.fill", "map.fill", "building.columns.fill", "scalemass.fill",
                          "briefcase.fill", "chart.bar.fill", "chart.line.uptrend.xyaxis", "eurosign.circle.fill",
                          "cpu.fill", "desktopcomputer", "chevron.left.forwardslash.chevron.right", "brain.head.profile",
                          "heart.fill", "cross.case.fill", "pills.fill", "paintpalette.fill", "music.note",
                          "theatermasks.fill", "camera.fill", "pencil.and.ruler.fill", "character.book.closed.fill",
                          "quote.bubble.fill", "person.2.fill", "star.fill", "lightbulb.fill", "calendar",
                          "clock.fill", "flag.fill", "bolt.fill", "gearshape.fill"]
    private let grid = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        FolderIcon(folder: folder).frame(width: 120, height: 100)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    TextField("Nom du dossier", text: $folder.name)
                }
                Section("Couleur") {
                    LazyVGrid(columns: grid, spacing: 10) {
                        ForEach(Self.colors, id: \.self) { hex in
                            Circle().fill(Color(hex: hex)).frame(width: 32, height: 32)
                                .overlay(Circle().stroke(Color.primary, lineWidth: folder.colorHex == hex ? 2.5 : 0).padding(-4))
                                .onTapGesture { folder.colorHex = hex }
                        }
                    }
                    .padding(.vertical, 6)
                }
                ForEach(FolderSymbols.groups) { group in
                    Section(group.id) {
                        LazyVGrid(columns: grid, spacing: 12) {
                            ForEach(group.names, id: \.self) { name in
                                FolderGlyph(name: name)
                                    .foregroundStyle(Color.primary)
                                    .frame(width: 24, height: 24)
                                    .frame(width: 40, height: 40)
                                    .background(folder.icon == name ? Color.indigo.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                    .onTapGesture { folder.icon = name; emoji = "" }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                Section("…ou un emoji") {
                    TextField("…ou un emoji (📚, ⚖️, 🧬…)", text: $emoji)
                        .onChange(of: emoji) { _, v in
                            if let c = v.last { folder.icon = String(c); if v.count > 1 { emoji = String(c) } }
                        }
                }
            }
            .navigationTitle(store.folder(id: folder.id) == nil ? "Nouveau dossier" : "Modifier le dossier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        if folder.name.trimmingCharacters(in: .whitespaces).isEmpty { folder.name = "Nouveau dossier" }
                        store.saveFolder(folder)
                        dismiss()
                    }
                    .bold()
                }
            }
            .onAppear { if folder.iconIsEmoji { emoji = folder.icon } }
        }
    }
}

struct MoveSheet: View {
    let items: [FolderContentView.MoveItem]
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    init(item: FolderContentView.MoveItem) { items = [item] }
    init(items: [FolderContentView.MoveItem]) { self.items = items }

    /// Dossiers possibles (sans les dossiers déplacés ni leurs sous-dossiers).
    private var targets: [LibraryFolder] {
        let moved = Set(items.filter { $0.kind == .folder }.map(\.id))
        return store.folders.filter { f in
            guard !moved.isEmpty else { return true }
            var cur: UUID? = f.id
            while let c = cur { if moved.contains(c) { return false }; cur = store.folder(id: c)?.parentID }
            return true
        }
        .sorted { store.folderPath($0).localizedStandardCompare(store.folderPath($1)) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                row("Mes carnets (racine)", icon: "books.vertical", target: nil)
                ForEach(targets) { f in
                    Button { move(to: f.id) } label: {
                        HStack {
                            FolderIcon(folder: f).frame(width: 34, height: 28)
                            Text(store.folderPath(f))
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("Déplacer vers…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
        }
    }

    private func row(_ title: String, icon: String, target: UUID?) -> some View {
        Button { move(to: target) } label: { Label(title, systemImage: icon) }.foregroundStyle(.primary)
    }

    private func move(to target: UUID?) {
        for item in items {
            switch item.kind {
            case .document: store.moveDocument(item.id, to: target)
            case .folder: store.moveFolder(item.id, to: target)
            }
        }
        dismiss()
    }
}

// MARK: - Corbeille

struct TrashView: View {
    @Environment(LibraryStore.self) private var store
    @State private var confirmID: UUID?

    var body: some View {
        List {
            Section {
                ForEach(store.trashedDocuments) { doc in
                    let days = max(0, LibraryStore.trashDays - Calendar.current.dateComponents([.day], from: doc.deletedAt ?? .now, to: .now).day!)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(doc.title).font(.headline)
                        Text("\(doc.slides.count) pages · supprimé définitivement dans \(days) j").font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .leading) {
                        Button("Restaurer") { store.restoreDocument(doc.id) }.tint(.green)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Supprimer", role: .destructive) { confirmID = doc.id }
                    }
                    .contextMenu {
                        Button("Restaurer", systemImage: "arrow.uturn.backward") { store.restoreDocument(doc.id) }
                        Button("Supprimer définitivement", systemImage: "trash", role: .destructive) { confirmID = doc.id }
                    }
                }
            } footer: {
                Text("Les carnets restent ici \(LibraryStore.trashDays) jours. Glisse vers la droite pour restaurer.")
            }
        }
        .navigationTitle("Corbeille")
        .confirmationDialog("Supprimer définitivement ?", isPresented: Binding(get: { confirmID != nil }, set: { if !$0 { confirmID = nil } }),
                            titleVisibility: .visible) {
            Button("Supprimer définitivement", role: .destructive) { if let id = confirmID { store.deletePermanently(id) } }
        } message: { Text("Une sauvegarde .sidenotes peut encore exister dans ton dossier de sauvegarde.") }
    }
}

// MARK: - Emplacement de la bibliothèque (premier lancement / reconnexion)

struct StorageSetupView: View {
    @Environment(LibraryStore.self) private var store
    @State private var picking = false
    @State private var error: String?
    private var storage: StorageManager { StorageManager.shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: storage.needsReconnect ? "arrow.triangle.2.circlepath.icloud" : "icloud.and.arrow.down")
                        .font(.system(size: 46)).foregroundStyle(.indigo)
                    Text(storage.needsReconnect ? "Retrouve ta bibliothèque" : "Où ranger tes carnets ?")
                        .font(.title.bold())
                    Text(storage.needsReconnect
                         ? "Ta bibliothèque est dans un dossier hors de l'app (souvent après une réinstallation). Choisis-le à nouveau : tout revient tel quel, réglages compris."
                         : "Choisis iCloud Drive : tes carnets sont synchronisés entre ton iPhone et ton iPad, et ne sont jamais perdus, même si l'app est supprimée et réinstallée.")
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Touche « Choisir un dossier »", systemImage: "1.circle")
                        Label("Va dans **iCloud Drive** (ou « Sur mon iPhone »)", systemImage: "2.circle")
                        Label(LocalizedStringKey(storage.needsReconnect
                                                 ? "Sélectionne le dossier **Sidenotes Library** (ou celui qui le contient)"
                                                 : "Touche **Ouvrir** : un dossier « Sidenotes Library » y sera créé"),
                              systemImage: "3.circle")
                    }
                    .font(.subheadline)
                    .padding(16)
                    .glass(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Button { picking = true } label: {
                        Label("Choisir un dossier", systemImage: "folder").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(storage.needsReconnect ? "Continuer sans (bibliothèque vide pour l'instant)" : "Sur cet appareil seulement") {
                        if storage.needsReconnect { storage.dismissReconnect(); store.load() }
                        else {
                            do { try store.moveLibraryToDevice() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity)

                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                .padding(24)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    // On laisse l'explorateur se fermer complètement avant de basculer la bibliothèque.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        do { try store.moveLibrary(to: url) } catch { self.error = error.localizedDescription }
                    }
                case .failure(let e):
                    error = e.localizedDescription
                }
            }
        }
    }
}

// MARK: - Import PDF

struct PDFImportItem: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

/// Nouveau carnet à partir d'un PDF : une page du PDF = une page du carnet, couverture en option.
struct PDFImportSheet: View {
    let item: PDFImportItem
    let folderID: UUID?
    let onCreate: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var cover = false
    @State private var coverHex = FolderContentView.coverColors[0]
    @State private var error: String?
    @State private var working = false

    private var pageCount: Int { PDFDocument(url: item.url)?.pageCount ?? 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titre du carnet", text: $title)
                } footer: {
                    Text("\(pageCount) page\(pageCount > 1 ? "s" : "") : chacune devient une page du carnet, sur laquelle tu peux écrire.")
                }
                Section {
                    Toggle("Ajouter une page de couverture", isOn: $cover.animation(Motion.snappy))
                    if cover {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(FolderContentView.coverColors, id: \.self) { hex in
                                    Circle().fill(Color(hex: hex)).frame(width: 30, height: 30)
                                        .overlay(Circle().stroke(Color.primary, lineWidth: coverHex == hex ? 2.5 : 0).padding(-4))
                                        .onTapGesture { coverHex = hex }
                                }
                            }
                            .padding(.vertical, 6).padding(.horizontal, 4)
                        }
                    }
                } header: { Text("Couverture") } footer: {
                    Text("La couleur sert aussi pour la tuile du carnet dans la bibliothèque.")
                }
            }
            .navigationTitle("Importer un PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Créer") {
                            working = true
                            do {
                                let id = try store.importPDF(from: item.url, title: title, cover: cover,
                                                             coverHex: coverHex, folderID: folderID)
                                try? FileManager.default.removeItem(at: item.url)
                                onCreate(id)
                            } catch let e {
                                error = e.localizedDescription
                            }
                            working = false
                        }
                        .bold()
                    }
                }
            }
            .alert("Import impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
            .onAppear { if title.isEmpty { title = item.name } }
        }
    }
}

// MARK: - Flashcards depuis l'accueil

/// Réviser sans ouvrir le carnet : on choisit le carnet, puis ses flashcards.
struct FlashcardsHub: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var opened: ScanDocument?

    var body: some View {
        NavigationStack {
            List {
                let withCards = store.sortedDocuments.filter { !$0.decks.isEmpty }
                let others = store.sortedDocuments.filter { $0.decks.isEmpty }
                if !withCards.isEmpty {
                    Section("Paquets prêts") { ForEach(withCards) { row($0) } }
                }
                if !others.isEmpty {
                    Section("Créer des flashcards") { ForEach(others) { row($0) } }
                }
            }
            .overlay { if store.sortedDocuments.isEmpty { ContentUnavailableView("Aucun carnet", systemImage: "books.vertical") } }
            .navigationTitle("Flashcards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .sheet(item: $opened) { doc in
                FlashcardsView(docID: doc.id, currentPageID: nil, pageIDs: doc.slides.map(\.id))
                    .environment(store)
            }
        }
    }

    private func row(_ doc: ScanDocument) -> some View {
        Button { opened = doc } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 4).fill(Color(hex: doc.coverHex ?? Swatches.covers[0])).frame(width: 24, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.title).font(.body.weight(.medium))
                    Text(doc.decks.isEmpty ? "Aucun paquet" : "\(doc.decks.count) paquet\(doc.decks.count > 1 ? "s" : "") · \(doc.decks.reduce(0) { $0 + $1.cards.count }) cartes")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
