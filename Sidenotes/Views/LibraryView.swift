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
    @State private var keepSetup = false
    @State private var newCourse = false
    @State private var createdPhotoCourse: UUID?
    private var photoMode: PhotoMode { PhotoMode.shared }

    var body: some View {
        let showSetup = storage.isFirstLaunch || storage.needsReconnect || keepSetup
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
        .allowsHitTesting(!showSetup)
        .accessibilityHidden(showSetup)
        // Écran d'installation affiché par-dessus (et non dans une feuille) : sur iPad, ouvrir l'explorateur
        // de fichiers depuis une feuille qui se ferme ensuite faisait planter l'app.
        .overlay {
            if showSetup {
                StorageSetupView { keepSetup = false }.environment(store)
                    .background(AppBackground())
                    .onAppear { keepSetup = true }
                    .transition(.opacity)
            }
        }
        .animation(Motion.gentle, value: showSetup)
        // Mode photo (accueil ou icône de l'app) : le carnet du cours s'ouvre, sa caméra par-dessus.
        .onChange(of: photoMode.openRequest) { _, id in openRequested(id) }
        .onAppear { openRequested(photoMode.openRequest) }
        .onChange(of: store.documents.count) { _, _ in openRequested(photoMode.openRequest) }
        .sheet(isPresented: Binding(get: { photoMode.showPicker }, set: { photoMode.showPicker = $0 })) {
            PhotoModeSheet(onStart: { id in
                photoMode.showPicker = false
                photoMode.start(id)
            }, onNewCourse: {
                photoMode.showPicker = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { newCourse = true }
            })
            .environment(store)
        }
        .sheet(isPresented: $newCourse, onDismiss: {
            guard let id = createdPhotoCourse else { return }
            createdPhotoCourse = nil
            photoMode.start(id)
        }) {
            NewNotebookSheet(folderID: nil, startAsLecture: true) { id in
                createdPhotoCourse = id
                newCourse = false
            }
            .environment(store)
        }
    }

    private func openRequested(_ id: UUID?) {
        guard let id, !store.documents.isEmpty else { return }      // bibliothèque pas encore chargée : on attend
        photoMode.openRequest = nil
        guard store.activeDocuments.contains(where: { $0.id == id }) else {
            photoMode.pendingCamera = nil
            photoMode.showPicker = true                               // le dernier cours n'existe plus : choisir
            return
        }
        path = [.notebook(id)]
    }
}

struct FolderContentView: View {
    let folderID: UUID?
    @Binding var path: [LibraryRoute]
    var zoom: Namespace.ID
    @Environment(LibraryStore.self) private var store
    /// Fenêtre « Nouveau carnet » : ouverte AVEC son réglage (cours ou non, dossier), pour qu'elle ne démarre
    /// jamais avec l'ancienne valeur (piège de SwiftUI quand on change un réglage et ouvre la fenêtre d'un même geste).
    struct NewNotebookRequest: Identifiable {
        let id = UUID()
        var asCourse = false
        var folder: LibraryFolder? = nil
    }
    @State private var newNotebookRequest: NewNotebookRequest?
    @State private var createdNotebookRoute: [LibraryRoute]?
    @State private var editingFolder: LibraryFolder?
    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var deleteDocID: UUID?
    @State private var deleteFolderID: UUID?
    @State private var moving: MoveItem?
    @State private var coverEditing: CoverEditTarget?
    @State private var showSettings = false
    @State private var dataFolderError: String?
    @State private var showImporter = false
    @State private var importIsPDF = false      // type du fichier attendu par le sélecteur (gardé après sa fermeture)
    @State private var showFlashcardsHub = false
    // Sélection multiple (appui long)
    @State private var selecting = false
    @State private var selectedDocs: Set<UUID> = []
    @State private var selectedFolders: Set<UUID> = []
    @State private var suppressTapUntil = Date.distantPast   // le toucher qui suit un appui long est ignoré
    @State private var confirmDeleteSelection = false
    @State private var movingSelection = false
    @State private var showPDFImporter = false
    @State private var pdfToImport: PDFImportItem?
    // Glisser-déposer : carnet ou dossier maintenu, position du doigt, cadres des dossiers (cibles).
    @State private var dragItem: MoveItem?
    @State private var liftedID: UUID?           // élément soulevé par l'appui long en cours
    @State private var dragPoint: CGPoint = .zero
    @State private var dropFrames: [UUID: CGRect] = [:]
    @State private var sweepFrames: [UUID: CGRect] = [:]
    @State private var sweepActive = false
    @GestureState private var liftActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let trashDrop = UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!
    private static let parentDrop = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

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

    /// Résumé accessible des propriétés réellement enregistrées, sans modifier l'apparence de la tuile.
    private func notebookDescription(_ doc: ScanDocument) -> String {
        var parts = [doc.lectureTemplate == nil ? "Carnet libre" : "Cours avec diapos"]
        if let page = doc.slides.first(where: { !$0.isCover }) {
            let paper = PaperSpec.of(page, in: doc)
            parts += [paper.style.label, paper.tone.label,
                      page.lecture?.landscape == true || (page.lecture == nil && (page.landscape ?? doc.landscape ?? false)) ? "Paysage" : "Portrait"]
            if let template = page.lecture { parts.append("\(template.count) diapos par page") }
        }
        if doc.slides.contains(where: { $0.isCover }) {
            parts.append("Avec couverture")
            if let i = Swatches.covers.firstIndex(of: doc.coverHex ?? ""), Swatches.coverNames.indices.contains(i) {
                parts.append(Swatches.coverNames[i])
            }
            parts.append((doc.coverStyle.flatMap(CoverStyle.init(rawValue:)) ?? .classic).label)
            parts.append(doc.coverLabel.flatMap(CoverLabel.init(rawValue:))?.label ?? "Auto")
            parts.append(NoteFonts.label(doc.coverFont ?? "system-serif"))
        }
        return parts.joined(separator: ", ")
    }

    // Frontières de types stables : préserver les ancres et les gestes de la grille.
    private var librarySurface: AnyView {
        AnyView(
            ZStack(alignment: .bottom) {
                AppBackground()
                if subfolders.isEmpty && docs.isEmpty && folderID == nil && store.trashedDocuments.isEmpty && store.trashedFolders.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                        if folderID == nil { favoritesRow }
                        if folderID != nil && dragItem != nil { parentDropZone }
                        LazyVGrid(columns: columns, spacing: 24) {
                            ForEach(Array(subfolders.enumerated()), id: \.element.id) { n, f in
                                Button {
                                    if Date() < suppressTapUntil { return }
                                    if selecting { toggle(folder: f.id) } else { path.append(.folder(f.id)) }
                                } label: {
                                    FolderTile(folder: f, count: store.subfolders(of: f.id).count + store.documents(in: f.id).count)
                                        .overlay(alignment: .topLeading) { if selecting { checkmark(selectedFolders.contains(f.id)) } }
                                }
                                .buttonStyle(PressStyle())
                                // Appui long : sélection multiple ; puis glisser sur un dossier pour l'y ranger.
                                // Posé avant le bouton ⋯ : maintenir ⋯ ouvre son menu sans lancer la sélection.
                                .simultaneousGesture(liftGesture(MoveItem(id: f.id, kind: .folder)))
                                .overlay(alignment: .topTrailing) {
                                    if !selecting { Menu { folderMenu(f) } label: { itemMenuLabel } }
                                }
                                .overlay {
                                    if isDropTarget(f.id) {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(Theme.ink, lineWidth: 3).padding(-4)
                                            .background(Theme.lavender.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous).inset(by: -4))
                                            .allowsHitTesting(false)
                                    }
                                }
                                .scaleEffect(isDropTarget(f.id) ? 1.06 : 1)
                                .opacity(dragItem?.id == f.id ? 0.35 : 1)
                                .background(GeometryReader { g in
                                    Color.clear.preference(key: DropFramesKey.self, value: [f.id: g.frame(in: .named("home"))])
                                        .preference(key: SweepFramesKey.self, value: [f.id: g.frame(in: .global)])
                                })
                                .staggeredAppear(n)
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                            }
                            ForEach(Array(docs.enumerated()), id: \.element.id) { n, doc in
                                Button {
                                    if Date() < suppressTapUntil { return }
                                    if selecting { toggle(doc: doc.id) } else { path.append(.notebook(doc.id)) }
                                } label: {
                                    NotebookCover(doc: doc).zoomSource(doc.id, in: zoom)
                                        .overlay(alignment: .topLeading) { if selecting { checkmark(selectedDocs.contains(doc.id)) } }
                                }
                                .buttonStyle(PressStyle())
                                .accessibilityIdentifier("library.notebook.\(doc.id.uuidString)")
                                .accessibilityValue(notebookDescription(doc))
                                .simultaneousGesture(liftGesture(MoveItem(id: doc.id, kind: .document)))
                                .overlay(alignment: .topTrailing) {
                                    if !selecting { Menu { menu(for: doc) } label: { itemMenuLabel } }
                                }
                                .opacity(dragItem?.id == doc.id ? 0.35 : 1)
                                .background(GeometryReader { g in
                                    Color.clear.preference(key: SweepFramesKey.self, value: [doc.id: g.frame(in: .global)])
                                })
                                .staggeredAppear(subfolders.count + n)
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 110)
                        .animation(Motion.snappy, value: docs.map(\.id))
                        .animation(Motion.snappy, value: subfolders.map(\.id))
                        }
                        .background(TwoFingerSelectionBridge(onSweep: selectSweep, onActive: { active in
                            sweepActive = active
                            if active { suppressTapUntil = Date().addingTimeInterval(2) }
                            else { suppressTapUntil = Date().addingTimeInterval(0.35) }
                        }))
                        .onPreferenceChange(SweepFramesKey.self) { sweepFrames = $0 }
                    }
                    .scrollDisabled(dragItem != nil)
                    .refreshable { store.load() }
                }
    
                VStack(spacing: 8) {
                    if selecting {
                        ScrollView(.horizontal, showsIndicators: false) { selectionBar }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    HStack(spacing: 10) {
                        Button { endSelection(); path.append(.trash) } label: {
                            HStack(spacing: 5) {
                                TrashDropIcon(open: isDropTarget(Self.trashDrop))
                                    .frame(width: 23, height: 25)
                                let count = store.trashedDocuments.count + store.trashedFolders.count
                                if count > 0 { Text("\(count)").monospacedDigit() }
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 42, minHeight: 44)
                            .padding(.horizontal, 8)
                        }
                        .buttonStyle(PressStyle())
                        .glassCapsule(interactive: true)
                        .accessibilityLabel("Corbeille, \(store.trashedDocuments.count + store.trashedFolders.count) éléments")
                        .tip("Corbeille", "Glisse les carnets et dossiers ici, ou touche pour les retrouver.", icon: "trash")
                        .background(GeometryReader { g in
                            Color.clear.preference(key: DropFramesKey.self, value: [Self.trashDrop: g.frame(in: .named("home"))])
                        })
                        .scaleEffect(isDropTarget(Self.trashDrop) ? 1.22 : 1)
                        .animation(reduceMotion ? nil : Motion.snappy, value: isDropTarget(Self.trashDrop))
                        Spacer(minLength: 0)
                        if !selecting {
                        ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                        if !Platform.isMac {
                            Button { PhotoMode.shared.showPicker = true } label: {
                                Label("Mode photo", systemImage: "camera.fill")
                                    .font(.headline).foregroundStyle(.white)
                                    .padding(.horizontal, 22).padding(.vertical, 16)
                            }
                            .buttonStyle(PressStyle())
                            .glassCapsule(tint: Theme.ink, interactive: true)
                            .accessibilityIdentifier("library.photoMode")
                        }
                        Button { newNotebookRequest = NewNotebookRequest() } label: {
                            Label("Nouveau carnet", systemImage: "plus")
                                .font(.headline).foregroundStyle(.white)
                                .padding(.horizontal, 28).padding(.vertical, 16)
                        }
                        .buttonStyle(PressStyle())
                        .glassCapsule(tint: .indigo, interactive: true)
                    }
                        HStack(spacing: 10) {
                            if !Platform.isMac {
                                Button { PhotoMode.shared.showPicker = true } label: { Image(systemName: "camera.fill").frame(width: 44, height: 44) }
                                    .glassCapsule(tint: Theme.ink, interactive: true)
                                    .accessibilityLabel("Mode photo")
                            }
                            Button { newNotebookRequest = NewNotebookRequest() } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                                .glassCapsule(tint: .indigo, interactive: true)
                                .accessibilityLabel("Nouveau carnet")
                        }
                        .foregroundStyle(.white)
                        }
                        }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            .coordinateSpace(name: "home")
            .onPreferenceChange(DropFramesKey.self) { dropFrames = $0 }
            .overlay(alignment: .topLeading) { dragPreview }
            .onChange(of: liftActive) { _, active in
                guard !active else { return }
                // Un geste annulé ne doit pas laisser une grille bloquée.
                DispatchQueue.main.async {
                    guard !liftActive else { return }
                    liftedID = nil
                    dragItem = nil
                }
            }
        )
    }

    // Le chrome de navigation conserve les mêmes commandes.
    private var libraryNavigation: AnyView {
        AnyView(
            librarySurface
            .navigationTitle(folder?.name ?? "Mes carnets")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // Accès directs, sans passer par un menu.
                    Button { if selecting { endSelection() } else { beginSelection() } } label: {
                        Image(systemName: selecting ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .accessibilityLabel(selecting ? "Quitter la sélection" : "Sélection multiple")
                    .tip("Sélection multiple", "Sélectionner plusieurs carnets ou dossiers.", icon: "checkmark.circle")
                    Button { editingFolder = LibraryFolder(name: "", parentID: folderID) } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel(folderID == nil ? "Nouveau dossier" : "Nouveau sous-dossier")
                    .tip("Nouveau dossier", "Créer un dossier dans cet emplacement.", icon: "folder.badge.plus")
                    Button { importIsPDF = true; showPDFImporter = true } label: { Image(systemName: "arrow.down.doc") }
                        .accessibilityLabel("Importer un PDF")
                        .tip("Importer un PDF", "Choisir un fichier PDF dans Fichiers.", icon: "arrow.down.doc")
                    Button { showFlashcardsHub = true } label: { Image(systemName: "rectangle.on.rectangle.angled") }
                        .accessibilityLabel("Flashcards")
                        .tip("Flashcards", "Réviser les cartes de tes carnets.", icon: "rectangle.on.rectangle.angled")
                    Menu {
                        Button("Nouveau carnet", systemImage: "book.closed") { newNotebookRequest = NewNotebookRequest() }
                        Button("Nouveau cours avec diapos", systemImage: "rectangle.split.2x1") { newNotebookRequest = NewNotebookRequest(asCourse: true) }
                        Button("Importer un carnet (.sidenotes)", systemImage: "square.and.arrow.down") { importIsPDF = false; showImporter = true }
                    } label: { Image(systemName: "plus.circle") }
                    .accessibilityLabel("Ajouter")
                    .tip("Ajouter", "Créer un carnet, un cours ou importer une sauvegarde.", icon: "plus.circle")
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
                        .tip("Réglages", "Personnaliser l'application et gérer les sauvegardes.", icon: "gearshape")
                    }
                }
            }
        )
    }

    // Présentations de carnets, dossiers et sélection.
    private var libraryNotebookSheets: AnyView {
        AnyView(
            libraryNavigation
            .sheet(item: $newNotebookRequest, onDismiss: {
                guard let route = createdNotebookRoute else { return }
                createdNotebookRoute = nil
                path.append(contentsOf: route)
            }) { req in
                NewNotebookSheet(folderID: req.folder?.id ?? folderID, startAsLecture: req.asCourse) { id in
                    createdNotebookRoute = (req.folder.map { [.folder($0.id)] } ?? []) + [.notebook(id)]
                    newNotebookRequest = nil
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
        )
    }

    // Présentations de réglages, distinctes des importations.
    private var librarySettingsSheets: AnyView {
        AnyView(
            libraryNotebookSheets
            .sheet(isPresented: $showFlashcardsHub) { FlashcardsHub().environment(store) }
            .sheet(isPresented: $showSettings) {
                SettingsView(chooseDataFolder: { purpose in
                    dataFolderError = nil
                    DataFolderAction.choose(purpose, store: store) { message, _ in dataFolderError = message }
                }, storageError: $dataFolderError).environment(store)
            }
        )
    }

    // Importeur unique : mêmes Binding et traitement qu'avant.
    private var libraryImporter: AnyView {
        AnyView(
            librarySettingsSheets
            // Un seul sélecteur de fichiers pour cet écran (deux sélecteurs sur la même vue se gênent) :
            // PDF ou carnet .sidenotes selon le bouton touché.
            .nativeFileImporter(isPresented: Binding(get: { showImporter || showPDFImporter },
                                               set: { if !$0 { showImporter = false; showPDFImporter = false } }),
                          allowedContentTypes: importIsPDF ? [.pdf] : [.sidenotes]) { result in
                let pdf = importIsPDF
                showImporter = false; showPDFImporter = false
                do {
                    let url = try result.get()
                    if pdf {
                        // Copie locale (rapatrie aussi un PDF d'iCloud Drive pas encore téléchargé).
                        let tmp = try PDFImporter.temporaryCopy(of: url)
                        pdfToImport = PDFImportItem(url: tmp, name: url.deletingPathExtension().lastPathComponent)
                    } else {
                        let id = try store.importNotebook(from: url)
                        store.moveDocument(id, to: folderID)
                        path.append(.notebook(id))
                    }
                } catch {
                    store.reportError((pdf ? "Import du PDF impossible : " : "Import du carnet impossible : ") + error.localizedDescription)
                }
            }
        )
    }

    // Dialogues de confirmation, dans leur ordre d'origine.
    var body: some View {
        AnyView(
            libraryImporter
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
        )
    }

    // MARK: Glisser-déposer

    /// Maintenir : sélection (comme avant). Puis glisser : le carnet ou dossier suit le doigt ;
    /// relâcher sur un dossier l'y range (avec toute la sélection s'il en fait partie).
    private func liftGesture(_ item: MoveItem) -> some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("home")))
            .updating($liftActive) { value, active, _ in
                if case .second(true, _) = value { active = true }
            }
            .onChanged { value in
                // `.first(true)` = le doigt vient de se poser (simple toucher possible) : on ne fait RIEN.
                // `.second` = l'appui long a réussi : sélection, puis glisser.
                guard !sweepActive, case .second(true, let d) = value else { return }
                if liftedID != item.id {
                    liftedID = item.id
                    // Le toucher qui termine l'appui long n'ouvre pas le carnet (sécurité : 2 s au plus).
                    suppressTapUntil = Date().addingTimeInterval(2)
                    if item.kind == .folder { beginSelection(folder: item.id) } else { beginSelection(doc: item.id) }
                }
                if let d {
                    if dragItem == nil, hypot(d.translation.width, d.translation.height) > 8 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(Motion.snappy) { dragItem = item }
                    }
                    dragPoint = d.location
                }
            }
            .onEnded { value in
                liftedID = nil
                guard !sweepActive, case .second(true, let final?) = value else {
                    dragItem = nil
                    return
                }
                dragPoint = final.location
                suppressTapUntil = Date().addingTimeInterval(0.4)
                guard let item = dragItem else { return }
                let target = currentDropTarget
                withAnimation(Motion.snappy) { dragItem = nil }
                guard let target else { return }
                var docsToMove = selectedDocs, foldersToMove = selectedFolders
                if item.kind == .document { docsToMove.insert(item.id) } else { foldersToMove.insert(item.id) }
                if target == Self.trashDrop {
                    let saved = withAnimation(reduceMotion ? nil : Motion.snappy) {
                        store.trashItems(documents: docsToMove, folders: foldersToMove)
                    }
                    guard saved else {
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                        return
                    }
                } else {
                    let dest: UUID? = target == Self.parentDrop ? folder?.parentID : target
                    foldersToMove.remove(target)
                    withAnimation(Motion.snappy) {
                        for id in docsToMove { store.moveDocument(id, to: dest) }
                        for id in foldersToMove { store.moveFolder(id, to: dest) }
                    }
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                endSelection()
            }
    }

    /// Dossier (ou zone « dossier parent ») sous le doigt.
    private var currentDropTarget: UUID? {
        guard let item = dragItem else { return nil }
        // Priorité à la corbeille fixe par-dessus la grille défilante.
        if dropFrames[Self.trashDrop]?.insetBy(dx: -12, dy: -12).contains(dragPoint) == true { return Self.trashDrop }
        return dropFrames.first { id, r in
            id != Self.trashDrop && r.contains(dragPoint) && id != item.id && !(selectedFolders.contains(id) && id != Self.parentDrop)
        }?.key
    }

    private func isDropTarget(_ id: UUID) -> Bool { dragItem != nil && currentDropTarget == id }

    private var parentDropZone: some View {
        let on = isDropTarget(Self.parentDrop)
        return Label("Dépose ici pour sortir de « \(folder?.name ?? "ce dossier") »", systemImage: "arrow.up.doc")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Theme.lavender.opacity(on ? 0.7 : 0.3), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: on ? 3 : 1.5, dash: on ? [] : [6, 4])))
            .scaleEffect(on ? 1.02 : 1)
            .padding(.horizontal, 20).padding(.top, 8)
            .background(GeometryReader { g in
                Color.clear.preference(key: DropFramesKey.self, value: [Self.parentDrop: g.frame(in: .named("home"))])
            })
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private var dragPreview: some View {
        if let item = dragItem {
            let count = max(selectedDocs.count + selectedFolders.count, 1)
            Group {
                if item.kind == .folder, let f = store.folder(id: item.id) {
                    FolderIcon(folder: f).frame(width: 84, height: 70)
                } else if let doc = store.document(item.id) {
                    RoundedRectangle(cornerRadius: 8).fill(Color(hex: doc.coverHex ?? Swatches.covers[0]))
                        .frame(width: 66, height: 88)
                        .overlay(Text(doc.title).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .lineLimit(3).multilineTextAlignment(.center).padding(6))
                }
            }
            .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
            .overlay(alignment: .topTrailing) {
                if count > 1 {
                    Text("\(count)").font(.caption.bold()).foregroundStyle(.white)
                        .padding(6).background(Theme.ink, in: Circle()).offset(x: 8, y: -8)
                }
            }
            .position(dragPoint)
            .allowsHitTesting(false)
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

    private func selectSweep(from: CGPoint, to: CGPoint) {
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
        suppressTapUntil = .distantPast
        liftedID = nil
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
    private var favoritesRow: some View {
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
    private func menu(for doc: ScanDocument) -> some View {
        Button(doc.favorite == true ? "Retirer des favoris" : "Ajouter aux favoris",
               systemImage: doc.favorite == true ? "heart.slash" : "heart") {
            store.setFavorite(!(doc.favorite ?? false), for: doc.id)
        }
        if !Platform.isMac, doc.lectureTemplate != nil {
            Button("Mode photo sur ce cours", systemImage: "camera") { PhotoMode.shared.start(doc.id) }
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
                        FavoriteBadge().padding(4)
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
                    FavoriteBadge().padding(6)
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
    var startAsLecture = false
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
    @State private var coverLabel: String?
    @State private var landscape = false
    @State private var horizontal = false
    @State private var lecture = false                 // « Cours avec diapos » : pages à cadres du mode cours
    @State private var lectureTemplate = LectureTemplate()
    @State private var lectureAppearance = LectureTemplate.legacyNoteAppearance
    @State private var creating = false
    @State private var pendingCreation: UUID?
    @State private var creationError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    preview
                    card {
                        Label("Type de carnet", systemImage: "rectangle.split.2x1").font(.subheadline.weight(.bold))
                        HStack(spacing: 12) {
                            kindTile("Carnet libre", detail: "Pages blanches, photos libres", icon: "book.closed", on: !lecture) { lecture = false }
                                .accessibilityIdentifier("newNotebook.kind.free")
                            kindTile("Cours avec diapos", detail: "Diapos dans des cadres, notes à côté", icon: "rectangle.split.2x1", on: lecture) { lecture = true }
                                .accessibilityIdentifier("newNotebook.kind.lecture")
                        }
                        if lecture {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top, spacing: 18) {
                                    LectureTemplatePicker(template: $lectureTemplate, noteAppearance: $lectureAppearance).frame(width: 330)
                                    LecturePagePreview(template: lectureTemplate, appearance: lectureAppearance).frame(maxWidth: 320, maxHeight: 400)
                                }
                                VStack(alignment: .leading, spacing: 14) {
                                    LecturePagePreview(template: lectureTemplate, appearance: lectureAppearance).frame(maxWidth: .infinity, maxHeight: 320)
                                    LectureTemplatePicker(template: $lectureTemplate, noteAppearance: $lectureAppearance)
                                }
                            }
                            Text("Pendant le cours, chaque diapo va dans le cadre suivant. Le rôle de chaque appareil (photographier ou écrire) se choisit au début du cours : ⋯ › Carnet › Mode cours.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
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
                            CoverStylePicker(style: $coverStyle, title: title, hex: coverHex, font: coverFont, label: coverLabel)
                            CoverLabelPicker(label: $coverLabel, title: title, hex: coverHex, font: coverFont,
                                             style: coverStyle, tone: tone)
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
            .accessibilityIdentifier("newNotebook.form")
            .scrollDismissesKeyboard(.interactively)
            .disabled(creating || pendingCreation != nil)
            .safeAreaInset(edge: .bottom) {
                if let creationError {
                    Text(creationError)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.card)
                        .accessibilityIdentifier("newNotebook.creationError")
                }
            }
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle("Nouveau carnet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pendingCreation == nil ? "Annuler" : "Fermer") { dismiss() }
                        .disabled(creating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if creating {
                        ProgressView().accessibilityLabel("Création du carnet")
                    } else {
                        Button(pendingCreation == nil ? "Créer" : "Réessayer") { createNotebook() }
                            .bold()
                            .accessibilityIdentifier("newNotebook.create")
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationCornerRadius(28)
        .modifier(PageSizedSheet())
        .interactiveDismissDisabled(creating)
        .onAppear { if startAsLecture { lecture = true } }
        .lavenderPanel()       // fenêtre claire : texte foncé lisible même en mode sombre
    }

    private func createNotebook() {
        guard !creating else { return }
        creating = true
        creationError = nil
        Task { @MainActor in
            await Task.yield()
            let id: UUID
            if let pendingCreation {
                id = pendingCreation
            } else {
                let doc = store.createDocument(title: title, cover: cover, coverHex: coverHex,
                                               paper: paper, tone: tone, folderID: folderID,
                                               coverFont: coverFont, landscape: landscape, horizontal: horizontal,
                                               coverStyle: cover ? coverStyle.rawValue : nil, coverLabel: coverLabel,
                                               lectureTemplate: lecture ? lectureTemplate : nil,
                                               lectureAppearance: lecture ? lectureAppearance : nil)
                id = doc.id
                pendingCreation = id
                if store.hasPendingWrites(for: id) {
                    creating = false
                    creationError = store.persistenceError ?? "Impossible d'enregistrer le carnet."
                    return
                }
            }
            guard store.retryNotebookCreation(id) else {
                creating = false
                creationError = store.persistenceError ?? "Impossible d'enregistrer le carnet. Réessaie."
                return
            }
            onCreate(id)
        }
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
                CoverThumb(cover: CoverInfo(title: title.isEmpty ? "Mon cours" : title, colorHex: coverHex, date: .now,
                                            font: coverFont, style: coverStyle.rawValue, label: coverLabel),
                           tone: tone, width: 140)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("newNotebook.coverPreview")
                    .accessibilityValue(coverLabel ?? "auto")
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

    private func kindTile(_ title: String, detail: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(Motion.snappy) { action() } } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.subheadline.weight(.bold))
                Text(detail).font(.caption).foregroundStyle(Theme.ink.opacity(0.7)).multilineTextAlignment(.leading)
            }
            .foregroundStyle(Theme.ink)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(on ? Theme.lavender.opacity(0.4) : Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(on ? Theme.ink.opacity(0.7) : Theme.ink.opacity(0.14), lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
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
    @State private var confirmFolderID: UUID?
    @State private var emptyIDs: [UUID] = []
    @State private var emptyFolderIDs: [UUID] = []
    @State private var confirmEmpty = false

    var body: some View {
        List {
            if !store.trashedFolders.isEmpty {
                Section("Dossiers") {
                    ForEach(store.trashedFolders) { folder in
                        Label(folder.name, systemImage: "folder.fill")
                            .swipeActions(edge: .leading) {
                                Button("Restaurer") { store.restoreFolder(folder.id) }.tint(.green)
                            }
                            .contextMenu {
                                Button("Restaurer", systemImage: "arrow.uturn.backward") { store.restoreFolder(folder.id) }
                                Button("Supprimer définitivement", systemImage: "trash", role: .destructive) { confirmFolderID = folder.id }
                            }
                    }
                }
            }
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
                Text("Les carnets supprimés seuls restent ici \(LibraryStore.trashDays) jours. Les dossiers et leur contenu restent restaurables jusqu'à suppression définitive confirmée. Glisse vers la droite pour restaurer.")
            }
        }
        .navigationTitle("Corbeille")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Vider la corbeille", role: .destructive) {
                    emptyIDs = store.trashedDocuments.map(\.id)
                    emptyFolderIDs = store.trashedFolders.map(\.id)
                    confirmEmpty = true
                }
                .disabled(store.trashedDocuments.isEmpty && store.trashedFolders.isEmpty)
            }
        }
        .alert("Vider la corbeille ?", isPresented: $confirmEmpty) {
            Button("Annuler", role: .cancel) { emptyIDs = []; emptyFolderIDs = [] }
            Button("Supprimer définitivement", role: .destructive) {
                let stillTrashed = Set(store.trashedDocuments.map(\.id))
                for id in emptyIDs where stillTrashed.contains(id) { store.deletePermanently(id) }
                for id in emptyFolderIDs { store.deleteTrashedFolderPermanently(id) }
                emptyIDs = []; emptyFolderIDs = []
            }
        } message: {
            Text("Supprimer définitivement \(emptyIDs.count) carnet(s) et \(emptyFolderIDs.count) dossier(s), contenu compris ? Les sauvegardes externes ne seront pas effacées.")
        }
        .alert("Supprimer définitivement ce dossier et tout son contenu ?", isPresented: Binding(get: { confirmFolderID != nil }, set: { if !$0 { confirmFolderID = nil } })) {
            Button("Annuler", role: .cancel) {}
            Button("Supprimer définitivement", role: .destructive) {
                if let id = confirmFolderID { store.deleteTrashedFolderPermanently(id) }
            }
        } message: { Text("Cette action ne peut pas être annulée. Les sauvegardes externes ne sont pas effacées.") }
        .confirmationDialog("Supprimer définitivement ?", isPresented: Binding(get: { confirmID != nil }, set: { if !$0 { confirmID = nil } }),
                            titleVisibility: .visible) {
            Button("Supprimer définitivement", role: .destructive) { if let id = confirmID { store.deletePermanently(id) } }
        } message: { Text("Une sauvegarde .sidenotes peut encore exister dans ton dossier de sauvegarde.") }
    }
}

// MARK: - Emplacement de la bibliothèque (premier lancement / reconnexion)

struct StorageSetupView: View {
    var onFinish: () -> Void = {}
    @Environment(LibraryStore.self) private var store
    @State private var message: String?
    @State private var ok = true
    @State private var reconnecting = StorageManager.shared.needsReconnect
    private var storage: StorageManager { StorageManager.shared }
    private var backup: BackupManager { BackupManager.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: reconnecting ? "arrow.triangle.2.circlepath.icloud" : "folder.badge.gearshape")
                    .font(.system(size: 46)).foregroundStyle(Theme.ink)
                Text(reconnecting ? "Retrouve ta bibliothèque" : "Où ranger tes carnets ?")
                    .font(.title.bold()).foregroundStyle(Theme.ink)
                Text(reconnecting
                     ? "Ta bibliothèque est dans un dossier hors de l'app (souvent après une réinstallation). Choisis-le à nouveau : tout revient tel quel, réglages compris."
                     : Platform.isMac
                        ? "Choisis le même dossier que sur ton iPad, dans iCloud Drive : le Mac, l'iPad et l'iPhone partagent tes carnets, et ils ne sont jamais perdus, même si l'app est supprimée."
                        : "Choisis un dossier hors de l'app (iCloud Drive pour la synchro iPhone ↔ iPad, ou « Sur mon iPad ») : tes carnets ne sont jamais perdus, même si l'app est supprimée.")
                    .foregroundStyle(Theme.ink.opacity(0.75))

                VStack(alignment: .leading, spacing: 8) {
                    if Platform.isMac {
                        Label("Clique sur « Choisir… »", systemImage: "1.circle")
                        Label("Dans la fenêtre, va dans **iCloud Drive** (colonne de gauche)", systemImage: "2.circle")
                        Label("**Sélectionne le dossier** de ta bibliothèque, puis clique sur **Ouvrir**", systemImage: "3.circle")
                    } else {
                        Label("Touche « Choisir… »", systemImage: "1.circle")
                        Label("Va dans **iCloud Drive** ou **Sur mon iPad**", systemImage: "2.circle")
                        Label("**Entre dans le dossier** voulu (touche-le), puis touche **Ouvrir** en haut à droite", systemImage: "3.circle")
                    }
                }
                .font(.subheadline).foregroundStyle(Theme.ink)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                row(title: "Bibliothèque", icon: "books.vertical.fill",
                    value: storage.isExternal ? storage.locationDescription : "Dans l'app (pas encore choisie)") {
                    choose(.library)
                }
                row(title: "Sauvegardes", icon: "externaldrive.fill.badge.timemachine",
                    value: backup.usesExternalFolder ? backup.folderDescription : "Dans l'app (facultatif)") {
                    choose(.backup)
                }

                if let message {
                    Text(message).font(.footnote).foregroundStyle(ok ? Color.green : Color.red)
                }

                Button {
                    if reconnecting && !storage.isExternal { storage.dismissReconnect(); store.load() }
                    else if !storage.isExternal { storage.markConfigured() }
                    onFinish()
                } label: {
                    Text(storage.isExternal ? "Terminer" : (reconnecting ? "Continuer sans (bibliothèque vide pour l'instant)" : "Plus tard : garder dans l'app"))
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.ink)
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .environment(\.colorScheme, .light)
    }

    private func row(title: String, icon: String, value: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(Theme.ink).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Theme.ink)
                Text(value).font(.footnote).foregroundStyle(Theme.ink.opacity(0.7)).lineLimit(2)
            }
            Spacer()
            Button("Choisir…", action: action).buttonStyle(.bordered).tint(Theme.ink)
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func choose(_ purpose: DataFolderPurpose) {
        message = nil
        DataFolderAction.choose(purpose, store: store) { text, success in
            message = text; ok = success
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
    @State private var pageCount = 0
    @State private var step: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titre du carnet", text: $title)
                } footer: {
                    Text("\(pageCount) page\(pageCount > 1 ? "s" : "") : chacune devient une page du carnet, sur laquelle tu peux écrire. Le texte du PDF est lu (même s'il est scanné) pour la recherche, les flashcards et l'IA.")
                }
                if working {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(step ?? "Préparation…").font(.subheadline).monospacedDigit()
                        }
                    }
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
                            Task {
                                do {
                                    let id = try await store.importPDF(from: item.url, title: title, cover: cover,
                                                                       coverHex: coverHex, folderID: folderID) { s in
                                        Task { @MainActor in step = PDFImportStepText.of(s) }
                                    }
                                    try? FileManager.default.removeItem(at: item.url)
                                    onCreate(id)
                                } catch let e {
                                    error = e.localizedDescription
                                }
                                working = false
                            }
                        }
                        .bold()
                    }
                }
            }
            .alert("Import impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
            .interactiveDismissDisabled(working)
            .onAppear {
                if title.isEmpty { title = item.name }
                do { pageCount = try PDFImporter.pageCount(item.url) } catch { self.error = error.localizedDescription }
            }
        }
    }
}

/// Texte de progression de l'import d'un PDF.
enum PDFImportStepText {
    static func of(_ s: PDFImporter.Step) -> String {
        switch s {
        case .copying(let n, let total): return "Import des pages : \(n) / \(total)"
        case .reading(let n, let total): return "PDF scanné : lecture du texte \(n) / \(total)"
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

private struct DropFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Pastille « favori » : petit cœur rose sur fond blanc dépoli, discret et moderne.
struct FavoriteBadge: View {
    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(LinearGradient(colors: [Color(hex: "#FF6F91"), Color(hex: "#E0457B")], startPoint: .top, endPoint: .bottom))
            .frame(width: 24, height: 24)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            .accessibilityLabel("Favori")
    }
}

/// Corbeille en deux parties : le couvercle s'ouvre au passage du groupe déplacé.
private struct TrashDropIcon: View {
    let open: Bool
    var body: some View {
        ZStack(alignment: .top) {
            Path { p in
                p.move(to: CGPoint(x: 4, y: 8)); p.addLine(to: CGPoint(x: 6, y: 23))
                p.addQuadCurve(to: CGPoint(x: 8, y: 24), control: CGPoint(x: 6, y: 24))
                p.addLine(to: CGPoint(x: 15, y: 24)); p.addQuadCurve(to: CGPoint(x: 17, y: 23), control: CGPoint(x: 17, y: 24))
                p.addLine(to: CGPoint(x: 19, y: 8)); p.closeSubpath()
                p.move(to: CGPoint(x: 9, y: 12)); p.addLine(to: CGPoint(x: 9, y: 20))
                p.move(to: CGPoint(x: 14, y: 12)); p.addLine(to: CGPoint(x: 14, y: 20))
            }.stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            Path { p in
                p.move(to: CGPoint(x: 2, y: 7)); p.addLine(to: CGPoint(x: 21, y: 7))
                p.move(to: CGPoint(x: 8, y: 7)); p.addLine(to: CGPoint(x: 8, y: 3))
                p.addLine(to: CGPoint(x: 15, y: 3)); p.addLine(to: CGPoint(x: 15, y: 7))
            }.stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .rotationEffect(.degrees(open ? -43 : 0), anchor: .topLeading)
                .offset(y: open ? -4 : 0)
        }.accessibilityHidden(true)
    }
}
