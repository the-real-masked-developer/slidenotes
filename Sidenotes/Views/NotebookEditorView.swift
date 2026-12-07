import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// Carnet ouvert, façon GoodNotes : pages qui défilent, outils en haut, écriture directe.
/// Onglets : plusieurs carnets ouverts, on passe de l'un à l'autre.
struct EditorTabs {
    var ids: [UUID]
    var active: UUID
    var select: (UUID) -> Void
    var close: (UUID) -> Void
    var add: () -> Void
}

struct NotebookEditorView: View {
    let docID: UUID
    @Environment(LibraryStore.self) private var store
    @State private var model: NotebookEditorModel?
    @State private var tabs: [UUID] = []
    @State private var pickingTab = false

    var body: some View {
        Group {
            if let model {
                EditorScreen(model: model, tabs: EditorTabs(
                    ids: tabs, active: model.docID,
                    select: { id in
                        if !tabs.contains(id) { tabs.append(id) }
                        open(id)
                    },
                    close: { close($0) },
                    add: { pickingTab = true }))
                    .id(model.docID)
                    .transition(.opacity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(Motion.snappy, value: model?.docID)
        .toolbar(.hidden, for: .navigationBar)
        .background(BackSwipeBlocker())     // pas de retour à l'accueil par glissement depuis le bord
        .task {
            if model == nil {
                tabs = [docID]
                open(docID)
            }
        }
        .sheet(isPresented: $pickingTab) {
            NotebookPicker(exclude: tabs) { id in
                pickingTab = false
                if !tabs.contains(id) { tabs.append(id) }
                open(id)
            }
            .environment(store)
            .lavenderPanel()
        }
    }

    private func open(_ id: UUID) {
        guard model?.docID != id else { return }
        model?.saveNow()
        store.prepare(id)                 // fichiers iCloud éventuellement à télécharger
        model = NotebookEditorModel(docID: id, store: store)
    }

    private func close(_ id: UUID) {
        guard tabs.count > 1 else { return }
        tabs.removeAll { $0 == id }
        if model?.docID == id, let next = tabs.last { open(next) }
    }
}

/// Choisir un carnet à ouvrir dans un nouvel onglet : on parcourt dossiers et sous-dossiers,
/// on cherche partout, ou on importe directement un PDF depuis Fichiers.
private struct NotebookPicker: View {
    let exclude: [UUID]
    let onPick: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PickerFolderLevel(folderID: nil, exclude: exclude, onPick: onPick)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
        }
        .tint(Theme.ink)
    }
}

private struct PickerFolderLevel: View {
    let folderID: UUID?
    let exclude: [UUID]
    let onPick: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @State private var query = ""
    @State private var importingPDF = false
    @State private var importError: String?
    @State private var importStep: String?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var folders: [LibraryFolder] { searching ? [] : store.subfolders(of: folderID) }
    private var docs: [ScanDocument] {
        let base = searching ? store.sortedDocuments.filter { $0.title.localizedCaseInsensitiveContains(query) }
                             : store.documents(in: folderID)
        return base.filter { !exclude.contains($0.id) }
            .sorted { ($0.favorite ?? false) && !($1.favorite ?? false) }
    }

    var body: some View {
        List {
            if !searching {
                Section {
                    Button { importingPDF = true } label: {
                        Label("Importer un PDF depuis Fichiers…", systemImage: "doc.badge.plus")
                    }
                }
            }
            if !folders.isEmpty {
                Section("Dossiers") {
                    ForEach(folders) { f in
                        NavigationLink {
                            PickerFolderLevel(folderID: f.id, exclude: exclude, onPick: onPick)
                        } label: {
                            HStack(spacing: 12) {
                                FolderIcon(folder: f).frame(width: 34, height: 28)
                                Text(f.name).font(.body.weight(.medium))
                                Spacer()
                                Text("\(store.subfolders(of: f.id).count + store.documents(in: f.id).count)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if !docs.isEmpty {
                Section(searching ? "Résultats" : "Carnets") {
                    ForEach(docs) { doc in
                        Button { onPick(doc.id) } label: { row(doc) }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Rechercher dans toute la bibliothèque")
        .overlay {
            if folders.isEmpty && docs.isEmpty && searching {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle(folderID.flatMap { store.folder(id: $0)?.name } ?? "Ouvrir dans un onglet")
        .navigationBarTitleDisplayMode(.inline)
        .nativeFileImporter(isPresented: $importingPDF, allowedContentTypes: [.pdf]) { result in
            let url: URL
            switch result {
            case .success(let picked): url = picked
            case .failure(let error): importError = error.localizedDescription; return
            }
            importStep = "Préparation…"
            Task {
                do {
                    let id = try await store.importPDF(from: url, title: url.deletingPathExtension().lastPathComponent,
                                                       cover: false, coverHex: Swatches.covers[0], folderID: folderID) { s in
                        Task { @MainActor in importStep = PDFImportStepText.of(s) }
                    }
                    importStep = nil
                    onPick(id)
                } catch {
                    importStep = nil
                    importError = error.localizedDescription
                }
            }
        }
        .overlay {
            if let importStep {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(importStep).font(.subheadline).monospacedDigit()
                }
                .padding(24)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(radius: 10)
            }
        }
        .alert("Import impossible", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importError ?? "") }
    }

    private func row(_ doc: ScanDocument) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4).fill(Color(hex: doc.coverHex ?? Swatches.covers[0]))
                .frame(width: 26, height: 34)
                .overlay {
                    if doc.slides.contains(where: \.isPDF) {
                        Image(systemName: "doc.richtext").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(doc.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                Text(doc.updatedAt.formatted(.relative(presentation: .named)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if doc.favorite == true { Image(systemName: "heart.fill").foregroundStyle(Color(hex: "#E0457B")) }
        }
    }
}

private struct GallerySheet: Identifiable {
    let id = UUID()
    let asSlides: Bool
}

private struct EditSession: Identifiable {
    let model: ReviewModel
    let isNew: Bool
    let showAI: Bool
    var id: UUID { model.id }
}

private struct ChromeHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 120
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct FixedHeaderBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 90
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct EditorScreen: View {
    @Bindable var model: NotebookEditorModel
    let tabs: EditorTabs
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var hSize

    @State private var showCapture = false
    @State private var showPages = false
    @State private var showSearch = false
    @State private var editing: EditSession?
    @State private var shareItems: ShareItems?
    @State private var exporting = false
    @State private var emergencySave = EmergencySavePolicy.Tracker()
    @State private var confirmGoodnotesExport = false
    @State private var exportError: String?
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var editingColor: Int?
    @State private var editingWidth: Int?
    @State private var showPhotoPicker = false
    @State private var showPDFImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photoAsImage = false          // photo : image libre (true) ou diapo à reconnaître (false)
    @State private var gallery: GallerySheet?        // galerie dans Sidenotes (accès à la galerie donné)
    @State private var showFlashcards = false
    @State private var showPhotoCamera = false
    @State private var showRemoteCapture = false            // Mac : photo prise par l'iPhone ou l'iPad
    @State private var answering: CaptureRequest?           // iPhone / iPad : photo demandée par le Mac
    @State private var showAIPanel = false
    @State private var showLecture = false
    @State private var showLectureCamera = false
    @State private var photoEdit: PhotoEdit?
    @State private var photoAI: PhotoEdit?
    @State private var photoText: UUID?
    @State private var lastEdit: PhotoEdit?
    @State private var lastAI: PhotoEdit?

    struct PhotoEdit: Identifiable {
        let photoID: UUID
        let review: ReviewModel
        var id: UUID { review.id }
    }
    @State private var confirmDeletePage = false
    @State private var chromeHeight: CGFloat = 120
    @State private var headerHeight: CGFloat = 90
    @State private var showToolOptions = false
    @State private var linkLocation: (UUID, CGPoint)?
    @State private var linkURL = ""
    @State private var linkTitle = ""
    @State private var showAddPanel = false
    @State private var showMorePanel = false
    @State private var showQuickColors = false
    /// Couleur maintenue dans la barre flottante : rangée (tag), position de départ, déplacement horizontal.
    /// (État du geste : remis à zéro tout seul si le geste s'interrompt.)
    @GestureState private var colorDrag: (tag: Int, from: Int, dx: CGFloat)?
    @State private var closingTab: UUID?
    @State private var showTablePicker = false
    @State private var undoTaps = 0
    /// Barre flottante (propriétés de l'outil) : toucher l'outil actif de la barre du haut l'affiche ou la masque.
    @AppStorage("editor.floatingBar") private var showBar = true
    @State private var redoTaps = 0
    @Namespace private var toolNS

    private var title: String { model.document?.title ?? "" }
    private var compact: Bool { hSize == .compact }

    // RG-66 : frontières de type stables, hors des pages et des gestes.
    // some View seul conserve les types génériques imbriqués dans les métadonnées Swift.
    // Le runtime de l'iPad v189 épuisait la pile en instanciant editorSurface.
    private var editorSurface: AnyView {
        AnyView(
            ZStack(alignment: .top) {
                Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                NotebookCanvas(model: model, topInset: chromeHeight + 10,
                               blocksInk: showMorePanel || showAddPanel || showQuickColors || showTablePicker,
                               toolOptionsOpen: showToolOptions,
                               hoverEnabled: scenePhase == .active && !showPhotoCamera && !showCapture
                                   && !showLecture && !showLectureCamera && !showFlashcards
                                   && editing == nil && photoEdit == nil && photoAI == nil && photoText == nil,
                               onDismissToolOptions: { showToolOptions = false },
                               onAddLink: { page, point in
                                   linkURL = ""; linkTitle = ""; linkLocation = (page, point)
                               })
                    .ignoresSafeArea()
                // Bouclier sous les barres du haut : aucun toucher (doigt ou Pencil) ne traverse jusqu'à la page.
                Color.white.opacity(0.001)
                    .frame(height: headerHeight)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .ignoresSafeArea(edges: .top)
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    header
                        .zIndex(1)                       // la barre flottante glisse depuis dessous la barre des outils
                    if showBar {
                        floatingBar
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .zIndex(0)
                    }
                }
                .background(GeometryReader { g in
                    Color.clear.preference(key: ChromeHeightKey.self, value: g.frame(in: .global).maxY)
                })
            }
            // Barre flottante masquée : la place reste réservée (les pages ne sautent pas).
            .onPreferenceChange(ChromeHeightKey.self) { h in if showBar || h > chromeHeight { chromeHeight = h } }
            .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
            .onChange(of: model.tool) { _, _ in showToolOptions = false }
            .overlay(alignment: .top) {
                if showToolOptions {
                    ScrollView {
                        ToolOptionsView(model: model)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxHeight: 540)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.ink.opacity(0.13), lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 16, y: 5)
                    .environment(\.colorScheme, .light)
                    .padding(.top, chromeHeight + 8)
                    .transition(.scale(scale: 0.96, anchor: .top).combined(with: .opacity))
                }
            }
            .animation(Motion.snappy, value: showToolOptions)
            .alert("Ajouter un lien", isPresented: Binding(get: { linkLocation != nil }, set: { if !$0 { linkLocation = nil } })) {
                TextField("Adresse HTTPS", text: $linkURL).textInputAutocapitalization(.never).keyboardType(.URL)
                TextField("Texte du lien (facultatif)", text: $linkTitle)
                Button("Annuler", role: .cancel) { linkLocation = nil }
                Button("Ajouter") {
                    if let (page, point) = linkLocation {
                        model.insertLink(linkURL, title: linkTitle, on: page, at: point)
                    }
                    linkLocation = nil
                }
            } message: { Text("Le lien sera placé à l'endroit touché.") }
            .overlay(alignment: .top) {
                if let t = model.toast {
                    Text(t).font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassCapsule()
                        .padding(.top, chromeHeight + 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: t) {
                            // Laisser le temps de lire la confirmation d'un transfert inter-apps.
                            let duration: Double = t == "Texte collé" || t == "Image collée" ? 6 : 2.5
                            do { try await Task.sleep(for: .seconds(duration)) }
                            catch { return }
                            guard !Task.isCancelled, model.toast == t else { return }
                            withAnimation { model.toast = nil }
                        }
                }
            }
            .animation(.snappy, value: model.toast)
        )
    }

    private var editorWithPhotoSheets: AnyView {
        AnyView(
            editorSurface
            .fullScreenCover(isPresented: $showPhotoCamera) {
                CaptureView(docID: model.docID, onCapture: { data, chosen in
                    if let r = answering {
                        model.answerCaptureRequest(r, data: data, chosen: chosen)     // photo demandée par le Mac
                        answering = nil
                    } else {
                        model.insertCapturedPhoto(data, chosen: chosen)
                    }
                }, onCaptureBatch: answering == nil && model.lectureTemplate != nil ? { url in
                    await model.insertQueuedLecturePhoto(url)
                } : nil).environment(store)
            }
            .onChange(of: model.photoRequest?.id) { _, _ in handlePhotoRequest() }
            .fullScreenCover(item: $photoEdit, onDismiss: finishCrop) { edit in CropEditorView(model: edit.review) }
            .sheet(item: $photoAI, onDismiss: finishAI) { edit in
                NavigationStack {
                    AIPanel(model: edit.review)
                        .navigationTitle("Assistant IA")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { photoAI = nil } } }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: Binding(get: { photoText != nil }, set: { if !$0 { photoText = nil; model.commit(); model.relayout() } })) {
                if let id = photoText { PhotoTextSheet(model: model, photoID: id) }
            }
            .overlay(alignment: .bottom) {
                bottomOverlay
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(Motion.snappy, value: model.selectedBoxID)
            }
            .fullScreenCover(isPresented: $showCapture, onDismiss: { model.externalChange() }) {
                CaptureView(docID: model.docID, insertAfter: model.currentPageID).environment(store)
            }
            .fullScreenCover(item: $editing, onDismiss: { model.externalChange() }) { session in
                PageEditorView(model: session.model, isNew: session.isNew, startWithAI: session.showAI,
                               onCancel: { editing = nil },
                               onValidate: {
                                   let saved: Bool
                                   if session.isNew {
                                       saved = store.addSlide(to: model.docID, model: session.model, after: model.currentPageID) != nil
                                   } else {
                                       saved = store.updateSlide(in: model.docID, model: session.model)
                                   }
                                   if saved {
                                       editing = nil
                                   } else {
                                       session.model.processingError = store.persistenceError ?? "Enregistrement impossible. Réessaie."
                                   }
                               })
            }
        )
    }

    private var editorWithSidebars: AnyView {
        AnyView(
            editorWithPhotoSheets
            .overlayPreferenceValue(FixedHeaderBoundsKey.self) { bounds in
                // Résoudre l'ancre dans le repère du volet, sans conversion globale ni état différé.
                if showPages, let bounds {
                    GeometryReader { g in
                        PagesSidebar(model: model,
                                 onSelect: { index in
                                     model.scrollTo(index)
                                     if compact { withAnimation(Motion.snappy) { showPages = false } }
                                 },
                                 onExport: { format, pages in export(format, pages: pages) },
                                 onOpenCopy: { id in
                                     // Une copie de la page, dans un nouveau carnet ouvert dans un nouvel onglet.
                                     model.saveNow()
                                     let n = (model.pageIDs.firstIndex(of: id) ?? 0) + 1
                                     if let doc = store.newDocument(copying: id, from: model.docID, title: "\(title) — copie de la page \(n)") {
                                         tabs.select(doc)
                                     }
                                 },
                                 onClose: { withAnimation(Motion.snappy) { showPages = false } })
                        .environment(store)
                        // Le bord supérieur du volet coïncide avec le bord inférieur du chrome fixe.
                        .padding(.top, max(0, g[bounds].maxY))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .transition(.move(edge: .leading))
                }
            }
            .overlay(alignment: .topTrailing) {
                // Volet IA de la page, à droite (mode cours) : s'ouvre et se ferme avec ✨.
                if showAIPanel {
                    LectureAIPanel(model: model) { withAnimation(Motion.snappy) { showAIPanel = false } }
                        .padding(.top, headerHeight)
                        .ignoresSafeArea()
                        .transition(.move(edge: .trailing))
                }
            }
            .overlay(alignment: .bottom) {
                // Mode cours : une diapo prise par l'autre appareil vient d'arriver.
                if let i = model.newSlideBanner {
                    Button {
                        model.scrollTo(i)
                        withAnimation(Motion.snappy) { model.newSlideBanner = nil }
                    } label: {
                        Label("Nouvelle diapo reçue · Voir", systemImage: "rectangle.stack.badge.plus")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Theme.ink, in: Capsule())
                            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                    }
                    .buttonStyle(PressStyle())
                    .padding(.bottom, 60)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: i) {
                        try? await Task.sleep(for: .seconds(12))
                        withAnimation(Motion.snappy) { if model.newSlideBanner == i { model.newSlideBanner = nil } }
                    }
                }
            }
            .animation(Motion.snappy, value: model.newSlideBanner)
            .overlay(alignment: .bottom) {
                // iPhone / iPad : le Mac attend une photo pour ce carnet.
                if let r = model.pendingCaptureRequest, !showPhotoCamera {
                    CaptureRequestBanner(request: r,
                                         onTake: { answering = r; model.saveNow(); showPhotoCamera = true },
                                         onLater: { withAnimation(Motion.snappy) { model.declineCaptureRequest() } })
                        .padding(.bottom, model.newSlideBanner != nil ? 118 : 60)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.snappy, value: model.pendingCaptureRequest?.id)
            .sheet(isPresented: $showRemoteCapture) {
                RemoteCaptureSheet(model: model)
            }
            .overlay {
                // Compagnon : petit trombone flottant (déplaçable), options de la dernière diapo et bulles de temps en temps.
                if !showAIPanel && !showPages {
                    CompanionOverlay(model: model, topInset: chromeHeight + 6, bottomInset: 90,
                                     onCamera: { if Platform.isMac { showRemoteCapture = true } else { showCapture = true } })
                        .ignoresSafeArea(.container, edges: .vertical)
                        .transition(.opacity)
                }
            }
            .sheet(isPresented: $showLecture) {
                LectureModeSheet(model: model,
                                 onStartCamera: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showLectureCamera = true } },
                                 onImportPDF: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showPDFImporter = true } })
                    .lavenderPanel()
            }
            .fullScreenCover(isPresented: $showLectureCamera) {
                LectureCameraView(model: model, onFinish: { showLectureCamera = false })
            }
            .overlay(alignment: model.layoutHorizontal ? .trailing : .bottom) {
                if model.pullProgress > 0 { PullToAddIndicator(progress: model.pullProgress).padding(24) }
            }
            .animation(Motion.snappy, value: model.pullProgress > 0)
        )
    }

    private var editorWithPresentations: AnyView {
        AnyView(
            editorWithSidebars
            .sheet(isPresented: $showSearch) {
                NotebookSearchView(model: model) { index in
                    showSearch = false
                    model.scrollTo(index)
                }
            }
            .sheet(isPresented: $showFlashcards) {
                FlashcardsView(docID: model.docID, currentPageID: model.currentPageID, pageIDs: model.pageIDs)
                    .environment(store)
            }
            .sheet(item: $shareItems) { item in
                if item.previewPDF, let url = item.urls.first {
                    PDFExportPreview(url: url)
                } else {
                    ShareSheet(items: item.urls)
                }
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
            .sheet(item: $gallery) { g in
                GalleryPickerView(asSlides: g.asSlides,
                                  onPick: { datas, slides in insertPicked(datas, asSlides: slides) },
                                  onSystemPicker: { photoAsImage = !g.asSlides; showPhotoPicker = true })
            }
            .nativeFileImporter(isPresented: $showPDFImporter, allowedContentTypes: [.pdf]) { result in
                switch result {
                case .success(let url): model.insertPDF(from: url)
                case .failure(let error): model.toast = "Import impossible : " + error.localizedDescription
                }
            }
            .onChange(of: photoItem) { _, item in importPhoto(item) }
            .alert("Fermer « \(store.document(closingTab ?? UUID())?.title ?? "ce carnet") » ?",
                   isPresented: Binding(get: { closingTab != nil }, set: { if !$0 { closingTab = nil } })) {
                Button("Annuler", role: .cancel) {}
                Button("Enregistrer et fermer") {
                    guard let id = closingTab else { return }
                    model.saveNow()
                    if tabs.ids.count > 1 { tabs.close(id) } else { dismiss() }
                }
            } message: {
                Text("Tout est enregistré au fur et à mesure ; le carnet est enregistré une dernière fois avant d'être fermé.")
            }
            .alert("Exporter vers Goodnotes ?", isPresented: $confirmGoodnotesExport) {
                Button("Exporter") { export(.goodnotes) }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Crée un nouveau carnet modifiable. Format expérimental : certaines largeurs, styles, rotations et objets complexes peuvent différer ou rester dans le fond PDF. Ton carnet Sidenotes reste intact.")
            }
            .alert("Export impossible", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(exportError ?? "") }
            .alert("Supprimer cette page ?", isPresented: $confirmDeletePage) {
                Button("Annuler", role: .cancel) {}
                Button("Supprimer la page", role: .destructive) {
                    if let id = model.currentPageID { model.deletePage(id) }
                }
            }
        )
    }

    private var inkReadProtection: AnyView {
        AnyView(
            VStack(spacing: 16) {
                Image(systemName: "lock.shield").font(.system(size: 34, weight: .semibold))
                Text("Encre indisponible").font(.title2.bold())
                Text("Une ou plusieurs pages ne sont pas lisibles ou attendent iCloud. L’édition est bloquée pour ne pas écraser tes notes. Réessaie après la synchronisation, sans supprimer le carnet.")
                    .multilineTextAlignment(.center)
                    .font(.subheadline)
                Button("Réessayer") { model.retryInkRead() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("notebook.retryInkRead")
                Button("Retour à la bibliothèque") { dismiss() }
                    .buttonStyle(.bordered)
            }
            .foregroundStyle(Theme.ink)
            .padding(24)
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel.ignoresSafeArea())
            .accessibilityIdentifier("notebook.inkReadBlocked")
        )
    }

    var body: some View {
        editorWithPresentations
        .allowsHitTesting(!model.inkReadBlocked)
        .accessibilityHidden(model.inkReadBlocked)
        .overlay {
            if model.inkReadBlocked { inkReadProtection }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            model.flushForSceneChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            saveIfBatteryCritical()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            saveIfBatteryCritical()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.flushForSceneChange() }
            else { saveIfBatteryCritical() }
            // L'ordre des callbacks parent/enfant n'est pas garanti.
            // Un second appel au gestionnaire est sans effet s'il traite déjà le lot.
            if phase == .background { BackupManager.shared.flush() }
        }
        .overlay(alignment: .top) {
            if store.newerFormat.contains(model.docID) {
                Label("Lecture seule : ce carnet vient d'une version plus récente de Sidenotes. Mets à jour l'app sur cet appareil pour le modifier (rien n'est perdu).",
                      systemImage: "lock.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.ink.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.top, 70).padding(.horizontal, 16)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("notebook.readOnlyNewer")
            }
        }
        .onAppear {
            #if !targetEnvironment(macCatalyst)
            UIDevice.current.isBatteryMonitoringEnabled = true
            #endif
            saveIfBatteryCritical()
            store.openNotebookID = model.docID
            if let doc = model.document { PhotoMode.shared.remember(doc) }
            if PhotoMode.shared.pendingCamera == model.docID, !Platform.isMac {
                PhotoMode.shared.pendingCamera = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if !model.inkReadBlocked { showLectureCamera = true }
                }
            }
        }
        .onDisappear {
            model.leave()
            if store.openNotebookID == model.docID { store.openNotebookID = nil }
        }
        .task {
            // Synchro avec l'autre appareil, économe en batterie : toutes les 4 s seulement quand le carnet est
            // aussi ouvert ailleurs ; sinon toutes les 15 s ; 30 s en mode Économie d'énergie ; rien en arrière-plan.
            while !Task.isCancelled {
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                // Photo demandée à l'iPhone / l'iPad : on regarde plus souvent, le temps de la recevoir.
                let wait: Double = model.waitingCapture != nil ? 2 : (lowPower ? 30 : (model.othersEditing.isEmpty ? 15 : 4))
                try? await Task.sleep(for: .seconds(wait))
                if scenePhase == .active { model.pollRemote() }
            }
        }
    }

    private func saveIfBatteryCritical() {
        #if !targetEnvironment(macCatalyst)
        let device = UIDevice.current
        let charging = device.batteryState == .charging || device.batteryState == .full
        if emergencySave.crossed(level: device.batteryLevel, charging: charging) {
            model.flushForSceneChange()
        }
        #endif
    }

    // MARK: Barre du haut (fixe, lavande unie)

    private var header: AnyView {
        AnyView(
            VStack(spacing: 0) {
                // Bande des onglets (Accueil, onglets, Rechercher, Exporter, Options) un ton plus foncé ;
                // l'onglet actif a la couleur de la barre d'outils et s'y fond, sans trait de séparation.
                tabRow
                    .background(Theme.lavenderDeep, ignoresSafeAreaEdges: .top)
                toolsRow
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Theme.lavender)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink.opacity(0.2)).frame(height: 0.5) }
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
            .environment(\.colorScheme, .light)
            .background(GeometryReader { g in
                Color.clear.preference(key: HeaderHeightKey.self, value: g.frame(in: .global).maxY)
            })
            .anchorPreference(key: FixedHeaderBoundsKey.self, value: .bounds) { $0 }
        )
    }

    /// Accueil, onglets façon navigateur, puis ajout de page, export PDF et options.
    private var tabRow: AnyView {
        AnyView(
            HStack(alignment: .bottom, spacing: 0) {
                barButton("house.fill", label: "Accueil", tip: "Revenir à la bibliothèque (tout est enregistré).") {
                    model.saveNow(); dismiss()
                }
                .padding(.leading, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(tabs.ids, id: \.self) { id in tab(id) }
                        Button { model.saveNow(); tabs.add() } label: {
                            Image(systemName: "plus").font(.system(size: 14, weight: .bold)).frame(width: 34, height: 34)
                        }
                        .accessibilityLabel("Ouvrir un autre carnet dans un onglet")
                        .tip("Nouvel onglet", "Ouvre un autre carnet à côté, pour passer de l'un à l'autre.", icon: "plus")
                        .padding(.bottom, 2)
                    }
                    .padding(.horizontal, 6)
                }
                Spacer(minLength: 4)
                if !compact {
                    barButton("magnifyingglass", label: "Rechercher", tip: "Chercher un mot dans le texte des diapos et des notes.") {
                        showSearch = true
                    }
                }
                barButton("rectangle.split.2x1", label: "Mode cours", tip: "Configurer, démarrer ou arrêter le mode cours.") { showLecture = true }
                addPageButton
                exportButton
                moreButton.padding(.trailing, 6)
            }
            .frame(height: 44)
        )
    }

    /// Un onglet, dessiné comme dans un navigateur : l'onglet actif se fond dans la barre d'outils.
    private func tab(_ id: UUID) -> some View {
        let on = id == tabs.active
        let doc = store.document(id)
        return HStack(spacing: 6) {
            Circle().fill(Color(hex: doc?.coverHex ?? Swatches.covers[0])).frame(width: 9, height: 9)
            Text(doc?.title ?? "Carnet")
                .font(.subheadline.weight(on ? .semibold : .regular))
                .lineLimit(1)
                .frame(minWidth: compact ? 100 : 150, maxWidth: compact ? 160 : 260, alignment: .leading)
            if on {
                if !model.othersEditing.isEmpty {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.green)
                        .symbolEffect(.variableColor.iterative, options: .repeat(2), value: model.othersEditing)
                        .accessibilityLabel("Aussi ouvert sur l'\(model.othersEditing[0])")
                }
                Button { newTitle = title; renaming = true } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 24)
                }
                .accessibilityLabel("Renommer le carnet")
                .popover(isPresented: $renaming) { renamePanel }
            }
            // Fermer l'onglet, comme dans GoodNotes : tout est déjà enregistré, on ferme directement.
            Button {
                if on { model.flushForSceneChange() }
                else { BackupManager.shared.requestImmediate(id) }
                if tabs.ids.count > 1 { tabs.close(id) } else { dismiss() }
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20)
                    .background(Theme.ink.opacity(on ? 0.1 : 0.06), in: Circle())
            }
            .padding(.leading, 6)
            .accessibilityLabel("Fermer le carnet")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background {
            if on { ChromeTabShape().fill(Theme.lavender).padding(.bottom, -1) }   // déborde d'1 pt : aucun liseré
        }
        .overlay(alignment: .trailing) {
            if !on { Rectangle().fill(Theme.ink.opacity(0.25)).frame(width: 1, height: 18) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !on { model.saveNow(); tabs.select(id) } }
        .animation(Motion.snappy, value: on)
    }

    private var renamePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renommer le carnet").font(.headline)
            HStack(spacing: 8) {
                TextField("Titre", text: $newTitle)
                    .textFieldStyle(.plain)
                    .submitLabel(.done)
                    .onSubmit { store.rename(model.docID, to: newTitle); renaming = false }
                if !newTitle.isEmpty {
                    Button { newTitle = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Effacer le titre")
                }
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                Button("Annuler") { renaming = false }
                Button("OK") { store.rename(model.docID, to: newTitle); renaming = false }.bold()
            }
        }
        .padding(18)
        .frame(width: 300)
        .foregroundStyle(Theme.ink)
        .presentationCompactAdaptation(.popover)
        .lavenderPanel()
    }

    private func barButton(_ icon: String, label: String, tip: String, size: CGFloat = 18,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).frame(width: 42, height: 40)
        }
        .accessibilityLabel(label)
        .buttonStyle(PressStyle())
        .tip(label, tip, icon: icon)
    }

    private var addPageButton: some View {
        Button { showAddPanel = true } label: {
            Image(systemName: "doc.badge.plus").font(.system(size: 19, weight: .semibold)).frame(width: 42, height: 40)
        }
        .accessibilityLabel("Ajouter une page")
        .buttonStyle(PressStyle())
        .tip("Ajouter une page", "Choisis le type et la couleur du papier, une page clavier, une image ou un PDF.", icon: "doc.badge.plus")
        .popover(isPresented: $showAddPanel) {
            AddPagePanel(model: model,
                         onImage: {
                             showAddPanel = false
                             DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openGallery(asSlides: false) }
                         },
                         onPDF: {
                             showAddPanel = false
                             DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPDFImporter = true }
                         },
                         onDone: { showAddPanel = false })
                .presentationCompactAdaptation(.popover)
                .lavenderPanel()
        }
    }

    private var exportButton: some View {
        Button { export(.pdf) } label: {
            Group {
                if exporting { ProgressView().tint(Theme.ink) } else {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 19, weight: .semibold))
                }
            }
            .frame(width: 42, height: 40)
        }
        .disabled(exporting)
        .accessibilityLabel("Exporter le carnet en PDF")
        .buttonStyle(PressStyle())
        .tip("Exporter en PDF", "Aperçu du PDF complet avant partage.", icon: "square.and.arrow.up")
    }

    private var moreButton: some View {
        Button { showMorePanel = true } label: {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 24, weight: .semibold)).frame(width: 44, height: 40)
        }
        .accessibilityLabel("Plus d'options")
        .buttonStyle(PressStyle())
        .popover(isPresented: $showMorePanel) {
            MorePanel(model: model, compact: compact,
                      onPaste: { providers in
                          let page = model.currentPageID
                          showMorePanel = false
                          model.paste(providers: providers, on: page)
                      }, action: { a in
                          showMorePanel = false
                          // On laisse la fenêtre se fermer avant d'en ouvrir une autre.
                          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                          switch a {
                          case .ai: openCurrentPage(showAI: true)
                          case .pageText: openCurrentPage(showAI: false)
                          case .flashcards: model.saveNow(); showFlashcards = true
                          case .exportPDF: export(.pdf)
                          case .exportPNG: export(.png)
                          case .exportNative: export(.native)
                          case .exportGoodnotes: confirmGoodnotesExport = true
                          case .search: showSearch = true
                          case .rename: newTitle = title; renaming = true
                          case .deletePage: confirmDeletePage = true
                          case .newTab: model.saveNow(); tabs.add()
                          case .paste: model.paste()
                          case .lecture: showLecture = true
                          }
                          }
                      })
                .environment(store)
                .presentationCompactAdaptation(.popover)
                .lavenderPanel()
        }
    }

    // MARK: Outils (barre fixe)

    /// Volet des pages à gauche ; outils au centre ; galerie et appareil photo tout à droite.
    private var toolsRow: AnyView {
        AnyView(
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    pageTools
                    Spacer(minLength: 4)
                    editorTools
                    Spacer(minLength: 4)
                    captureTools
                }.fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { pageTools; editorTools; captureTools }
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        )
    }

    private var pageTools: AnyView {
        AnyView(
            HStack(spacing: 4) {
                    barButton("sidebar.left", label: "Pages",
                              tip: "Volet des pages : aller à une page, sélectionner, exporter, pivoter, réorganiser.") {
                        withAnimation(Motion.snappy) { showPages.toggle() }
                    }
                    barButton("externaldrive.badge.checkmark", label: "Sauvegarder le carnet",
                              tip: "Enregistre le carnet et crée une copie manuelle indépendante.") {
                        Task { await model.saveManually() }
                    }
                    .disabled(BackupManager.shared.isRunning)
            }
        )
    }

    private var captureTools: AnyView {
        AnyView(
            HStack(spacing: 4) {
                    Button { showTablePicker = true } label: {
                        Image(systemName: "tablecells").font(.system(size: 18, weight: .semibold)).frame(width: 42, height: 40)
                    }
                    .accessibilityLabel("Insérer un tableau")
                    .buttonStyle(PressStyle())
                    .tip("Tableau", "Insérer un tableau sur la page, comme dans un traitement de texte.", icon: "tablecells")
                    .popover(isPresented: $showTablePicker) {
                        TableSizePicker { r, c, header, hex in
                            showTablePicker = false
                            model.insertTable(rows: r, columns: c, header: header, headerHex: hex)
                        }
                            .presentationCompactAdaptation(.popover)
                            .lavenderPanel()
                    }
                    barButton("photo.on.rectangle", label: "Galerie photo",
                              tip: "Ajouter une image de la galerie. Touche-la ensuite pour lire son texte, comme une diapo.") {
                        model.saveNow(); openGallery(asSlides: false)
                    }
                    Button {
                        model.saveNow()
                        if Platform.isMac { showRemoteCapture = true } else { showPhotoCamera = true }   // Mac : photo par l'iPhone / l'iPad
                    } label: {
                        Image(systemName: "camera.fill").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.panel).frame(width: 44, height: 38)
                            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .accessibilityLabel("Photographier une diapo sur cette page")
                    .buttonStyle(PressStyle())
                    .tip("Photographier une diapo", "La diapo est rognée, son texte est lu et elle arrive sur la page.", icon: "camera.fill")
                    if model.aiInPanel {
                        barButton("sparkles.rectangle.stack", label: "Volet IA",
                                  tip: "Notes de l'IA et questions sur la page affichée, dans un volet à droite.") {
                            withAnimation(Motion.snappy) { showAIPanel.toggle() }
                        }
                    }
            }
        )
    }

    private var editorTools: AnyView {
        AnyView(
            HStack(spacing: 2) {
                    // Le surligneur est dans la barre flottante (entre le stylo et la gomme) : ici, le stylo reste
                    // allumé pendant qu'on surligne.
                    ForEach(EditorTool.allCases.filter { ($0 != .hand || model.showHandTool) && $0 != .highlighter }, id: \.self) { t in
                        let active = model.tool == t || (t == .pen && model.tool == .highlighter)
                        Button {
                            // Outil déjà choisi : afficher / masquer la barre flottante (couleurs, épaisseurs, type de stylo…).
                            // Autre outil : le choisir, sa barre s'affiche.
                            withAnimation(Motion.snappy) {
                                if active {
                                    showBar.toggle()
                                } else {
                                    model.tool = t
                                    showBar = true
                                }
                            }
                        } label: {
                            Image(systemName: t == .pen ? model.penStyle.icon
                                  : t == .lasso ? model.lassoShape.icon
                                  : (t == .text && model.currentIsKeyboard ? "keyboard" : t.icon))
                                .font(.system(size: 18, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? Theme.panel : Theme.ink)
                                .frame(width: compact ? 38 : 46, height: 36)
                                .background {
                                    // La pastille de l'outil actif glisse d'un outil à l'autre.
                                    if active {
                                        RoundedRectangle(cornerRadius: 10).fill(Theme.ink)
                                            .matchedGeometryEffect(id: "tool", in: toolNS)
                                    }
                                }
                                .bounce(on: active)
                        }
                        .accessibilityLabel(t.label)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .tip(t.label, t.tip, icon: t.icon)
                    }
                }
                .animation(Motion.snappy, value: model.tool)
        )
    }

    // MARK: Barre flottante (propriétés de l'outil + annuler/rétablir)

    private var floatingBar: AnyView {
        AnyView(
            HStack(spacing: 2) {
                Button { undoTaps += 1; withAnimation(Motion.snappy) { model.undo() } } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 16, weight: .medium))
                        .frame(width: 34, height: 34).bounce(on: undoTaps)
                }
                .accessibilityLabel("Annuler").accessibilityIdentifier("editor.undo").buttonStyle(PressStyle()).disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.3)
                .tip("Annuler", "Défait la dernière action.", icon: "arrow.uturn.backward")
                Button { redoTaps += 1; withAnimation(Motion.snappy) { model.redo() } } label: {
                    Image(systemName: "arrow.uturn.forward").font(.system(size: 16, weight: .medium))
                        .frame(width: 34, height: 34).bounce(on: redoTaps)
                }
                .accessibilityLabel("Rétablir").accessibilityIdentifier("editor.redo").buttonStyle(PressStyle()).disabled(!model.canRedo).opacity(model.canRedo ? 1 : 0.3)
                .tip("Rétablir", "Refait l'action annulée.", icon: "arrow.uturn.forward")
                Divider().frame(height: 24).padding(.horizontal, 4)
                toolProperties
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                    .id(model.tool)
            }
            .animation(Motion.snappy, value: model.tool)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            .modifier(FloatingBarStyle(keyboard: model.tool == .text && model.currentIsKeyboard))
            .padding(.horizontal, 10)
        )
    }

    @ViewBuilder
    private var toolProperties: some View {
        switch model.tool {
        case .hand:
            hint("Un doigt pour défiler, deux pour zoomer")
        case .pen:
            toolOptionsButton(kind: .of(model.penStyle), hex: model.penColors[model.penColorIndex],
                              label: model.penStyle.label)
            highlighterSwitch
            eraserSwitch
            colorPresets($model.penColors, selected: $model.penColorIndex, tag: 0)
            addColorButton(highlighter: false)
            widthPresets($model.activePenWidths, selected: $model.penWidthIndex, color: Color(hex: model.penColors[model.penColorIndex]),
                         range: model.penWidthRange, dot: 1.2, tag: 0)
        case .highlighter:
            penReturnButton
            highlighterSwitch
            eraserSwitch
            colorPresets($model.highlighterColors, selected: $model.highlighterColorIndex, tag: 10)
            addColorButton(highlighter: true)
            widthPresets($model.highlighterWidths, selected: $model.highlighterWidthIndex,
                         color: Color(hex: model.highlighterColors[model.highlighterColorIndex]),
                         range: NotebookEditorModel.highlighterWidthRange, dot: 0.6, tag: 10)
            Button { showToolOptions.toggle() } label: {
                Label("\(Int((model.highlighterOpacity * 100).rounded())) %", systemImage: "drop.halffull")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 8).frame(height: 34)
                    .background(Theme.card, in: Capsule())
            }
            .accessibilityLabel("Opacité du surligneur")
            .accessibilityValue("\(Int((model.highlighterOpacity * 100).rounded())) pour cent")
        case .eraser:
            penReturnButton
            highlighterSwitch
            eraserSwitch
            Picker("Gomme", selection: $model.eraserPartial) {
                Text("Partielle").tag(true)
                Text("Trait entier").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
            if model.eraserPartial {
                widthPresets($model.eraserWidths, selected: $model.eraserWidthIndex, color: .gray,
                             range: NotebookEditorModel.eraserWidthRange, dot: 0.3, tag: 20)
            }
        case .lasso:
            // Deux icônes : contour libre en pointillés ou rectangle en pointillés (choix mémorisé).
            HStack(spacing: 4) {
                ForEach(LassoShape.allCases) { shape in
                    let on = model.lassoShape == shape
                    Button { withAnimation(Motion.snappy) { model.lassoShape = shape } } label: {
                        Image(systemName: shape.icon).font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(on ? Theme.panel : Color.primary)
                            .frame(width: 40, height: 34)
                            .background(on ? Theme.ink : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                    }
                    .accessibilityLabel(shape == .freehand ? "Lasso libre" : "Lasso rectangle")
                    .tip(shape == .freehand ? "Lasso libre" : "Lasso rectangle",
                         shape == .freehand ? "Entoure ce que tu veux sélectionner." : "Tire un cadre autour de ce que tu veux sélectionner.",
                         icon: shape.icon)
                }
            }
            if !compact { hint("Coins : agrandir · côtés : étirer · l'épaisseur ne change pas") }
        case .text:
            if model.currentIsKeyboard {
                RichTextToolbar(model: model)          // barre d'outils clavier
            } else {
                hint("Touche la page pour écrire")
            }
        }
    }

    /// Icône de l'outil, à gauche des couleurs : ouvre ses options (type d'écriture, stabilisation…).
    private func toolOptionsButton(kind: ToolIconKind, hex: String, label: String) -> some View {
        Button { showToolOptions.toggle() } label: {
            toolIconTile(kind, hex: hex, on: true)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .heavy)).foregroundStyle(Theme.ink)
                        .padding(2)
                }
        }
        .accessibilityLabel("Options : \(label)")
        .tip(label, "Touche pour changer le type d'écriture et la stabilisation du trait.", icon: model.penStyle.icon)

    }

    /// Icône d'outil dessinée (stylo bille, plume, pinceau, surligneur) : toutes à la même taille.
    private func toolIconTile(_ kind: ToolIconKind, hex: String, on: Bool) -> some View {
        ToolIcon(kind: kind, hex: hex)
            .frame(width: 26, height: 26)
            .frame(width: 34, height: 34)
            .background(on ? Theme.lavender.opacity(0.6) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(on ? Theme.ink : .clear, lineWidth: 1.5))
    }

    /// Stylo (quand on surligne ou gomme) : un toucher pour revenir au stylo.
    private var penReturnButton: some View {
        Button { withAnimation(Motion.snappy) { model.tool = .pen } } label: {
            toolIconTile(.of(model.penStyle), hex: model.penColors[model.penColorIndex], on: false)
        }
        .accessibilityLabel("Revenir au stylo")
    }

    /// Surligneur, entre le stylo et la gomme : son icône a la couleur du surligneur choisi.
    /// Un toucher pour surligner ; touché à nouveau : ses options (stabilisation, lignes droites…).
    @ViewBuilder
    private var highlighterSwitch: some View {
        let on = model.tool == .highlighter
        let icon = toolIconTile(.highlighter, hex: model.highlighterColors[model.highlighterColorIndex], on: on)
        if on {
            Button { showToolOptions.toggle() } label: {
                icon.overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .heavy)).foregroundStyle(Theme.ink)
                        .padding(3)
                }
            }
            .accessibilityLabel("Options : Surligneur")
            .accessibilityIdentifier("editor.highlighter")
            .tip("Surligneur", "Touche encore pour ses options : stabilisation, lignes droites.", icon: "highlighter")

        } else {
            Button { withAnimation(Motion.snappy) { model.tool = .highlighter } } label: { icon }
                .accessibilityLabel("Surligneur")
                .accessibilityIdentifier("editor.highlighter")
                .tip("Surligneur", "Surligner en transparence ; l'icône a la couleur choisie.", icon: "highlighter")
        }
    }

    /// Gomme, juste à côté du stylo : un toucher pour effacer, un autre pour revenir au stylo.
    private var eraserSwitch: some View {
        let on = model.tool == .eraser
        return Button { withAnimation(Motion.snappy) { if on { model.switchToPrevious() } else { model.tool = .eraser } } } label: {
            Image(systemName: on ? "eraser.fill" : "eraser").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(on ? Theme.panel : Color.primary)
                .frame(width: 34, height: 34)
                .background(on ? Theme.ink : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityLabel(on ? "Revenir à l'outil précédent" : "Gomme")
        .tip("Gomme", "Touche pour effacer, touche encore pour revenir au stylo.", icon: "eraser")
    }

    /// « + » à côté des couleurs : palettes, nouvelle couleur (sélecteur complet avec pipette), supprimer.
    private func addColorButton(highlighter: Bool) -> some View {
        Button { showQuickColors = true } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Circle().strokeBorder(Theme.ink.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5])))
                .frame(width: 32, height: 34)
        }
        .accessibilityLabel("Couleurs et palettes")
        .tip("Couleurs et palettes", "Changer une couleur, en ajouter (pipette comprise), en supprimer, ou choisir une palette.", icon: "paintpalette")
        .popover(isPresented: $showQuickColors) {
            QuickColorsPanel(model: model, highlighter: highlighter)
                .presentationCompactAdaptation(.popover)
                .lavenderPanel()
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 6)
    }

    /// 8 couleurs favorites, défilables : toucher = choisir ; toucher à nouveau = modifier la couleur.
    /// Maintenir puis glisser : réorganiser ; un trait vertical montre où la couleur sera déposée.
    private func colorPresets(_ colors: Binding<[String]>, selected: Binding<Int>, tag: Int) -> some View {
        let slot: CGFloat = compact ? 27 : 31
        let count = colors.wrappedValue.count
        let drag = colorDrag?.tag == tag ? colorDrag : nil
        // Espace d'insertion visé (0…count) pendant le glissé.
        let gap: Int? = drag.map { d in Self.colorGap(from: d.from, dx: d.dx, slot: slot, count: count) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(colors.wrappedValue.indices, id: \.self) { i in
                    let lifted = drag?.from == i
                    Circle()
                        .fill(Color(hex: colors.wrappedValue[i]))
                        .frame(width: slot - 9, height: slot - 9)
                        .overlay(Circle().stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
                        .overlay(Circle().stroke(Color.primary, lineWidth: selected.wrappedValue == i ? 2 : 0).padding(-3))
                        .scaleEffect(lifted ? 1.25 : (selected.wrappedValue == i ? 1.06 : 1))
                        .shadow(color: .black.opacity(lifted ? 0.3 : 0), radius: 4, y: 2)
                        .offset(x: lifted ? (drag?.dx ?? 0) : {
                            guard let d = drag, let g = gap else { return CGFloat.zero }
                            if g > d.from, i > d.from, i < g { return -slot }
                            if g <= d.from, i >= g, i < d.from { return slot }
                            return CGFloat.zero
                        }())
                        .animation(Motion.snappy, value: gap)
                        .zIndex(lifted ? 1 : 0)
                        .animation(Motion.bouncy, value: selected.wrappedValue)
                        .frame(width: slot, height: 34)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            // 2e toucher : la fenêtre des couleurs (modifier cette couleur, palettes…).
                            if selected.wrappedValue == i { showQuickColors = true } else { selected.wrappedValue = i }
                        }
                        .gesture(
                            LongPressGesture(minimumDuration: 0.35)
                                .sequenced(before: DragGesture(minimumDistance: 0))
                                .updating($colorDrag) { value, state, _ in
                                    // `.first` = appui en cours ; `.second` = appui long réussi (puis glissé).
                                    guard case .second(true, let d) = value else { return }
                                    if state == nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                                    state = (tag, i, d?.translation.width ?? 0)
                                }
                                .onEnded { value in
                                    guard case .second(true, let d?) = value else { return }
                                    let g = Self.colorGap(from: i, dx: d.translation.width, slot: slot, count: count)
                                    if let to = ReorderMath.destination(from: i, gap: g) {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(Motion.snappy) { model.moveQuickColor(from: i, to: to, highlighter: tag >= 10) }
                                    }
                                }
                        )
                        .accessibilityLabel("Couleur \(i + 1)")
                        .accessibilityHint("Touche à nouveau pour la modifier. Maintiens puis glisse pour la déplacer.")
                }
            }
            .overlay(alignment: .leading) {
                if let g = gap, let d = drag, g != d.from, g != d.from + 1 {
                    Capsule().fill(Theme.ink)
                        .frame(width: 3, height: 26)
                        .offset(x: CGFloat(g) * slot - 1.5)
                        .transition(.opacity)
                        .animation(Motion.snappy, value: g)
                        .allowsHitTesting(false)
                }
            }
        }
        .scrollDisabled(drag != nil)
        .frame(maxWidth: slot * CGFloat(min(count, 8)))
        .layoutPriority(-1)
    }

    /// Espace d'insertion visé (0…count) quand une couleur partie de `from` a glissé de `dx`.
    static func colorGap(from: Int, dx: CGFloat, slot: CGFloat, count: Int) -> Int {
        ReorderMath.gap(from: from, dx: dx, slot: slot, count: count)
    }

    /// Diamètre de la pastille = épaisseur réelle du trait à l'écran (au zoom actuel).
    private func realDot(_ w: CGFloat, exact: Bool = false) -> CGFloat {
        min(max(w * model.viewZoom, exact ? 0 : 1.5), 28)
    }

    /// 3 épaisseurs favorites : toucher = choisir ; toucher à nouveau = curseur pour l'ajuster (mémorisé).
    /// Sur iPhone, une seule pastille (l'épaisseur active) ouvre les trois choix + le curseur.
    @ViewBuilder
    private func widthPresets(_ widths: Binding<[CGFloat]>, selected: Binding<Int>, color: Color,
                              range: ClosedRange<CGFloat>, dot: CGFloat, tag: Int) -> some View {
        let exact = tag == 0 && model.usesGPenT
        if compact {
            let w = widths.wrappedValue[selected.wrappedValue]
            Circle().fill(color)
                .frame(width: realDot(w, exact: exact), height: realDot(w, exact: exact))
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
                .onTapGesture { editingWidth = tag + 9 }
                .popover(isPresented: Binding(get: { editingWidth == tag + 9 }, set: { if !$0 { editingWidth = nil } })) {
                    WidthPresetsPicker(widths: widths, selected: selected, color: color, range: range, dot: dot,
                                       precisePreview: exact, previewScale: exact ? model.viewZoom : 1)
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }
                .accessibilityLabel("Épaisseur")
        } else {
            HStack(spacing: 2) {
                ForEach(widths.wrappedValue.indices, id: \.self) { i in
                    let w = widths.wrappedValue[i]
                    Circle()
                        .fill(color)
                        .frame(width: realDot(w, exact: exact), height: realDot(w, exact: exact))
                        .frame(width: 30, height: 32)
                        .background(selected.wrappedValue == i ? Color.primary.opacity(0.12) : .clear, in: Circle())
                        .contentShape(Circle())
                        .animation(Motion.snappy, value: w)
                        .onTapGesture {
                            if selected.wrappedValue == i { editingWidth = tag + i } else { selected.wrappedValue = i }
                        }
                        .popover(isPresented: Binding(get: { editingWidth == tag + i }, set: { if !$0 { editingWidth = nil } })) {
                            WidthSlider(value: widths[i], range: range, color: color,
                                        previewScale: exact ? model.viewZoom : 1, precisePreview: exact)
                                .presentationCompactAdaptation(.popover)
                                .lavenderPanel()
                        }
                        .accessibilityLabel("Épaisseur \(i + 1)")
                        .accessibilityHint("Touche à nouveau pour l'ajuster")
                }
                // Curseur d'épaisseur directement dans la barre (règle l'épaisseur choisie).
                Slider(value: Binding(get: { Double(WidthScale.position(of: widths.wrappedValue[selected.wrappedValue], in: range)) },
                                      set: { widths.wrappedValue[selected.wrappedValue] = WidthScale.value(at: CGFloat($0), in: range) }),
                       in: 0...1)
                    .frame(width: 110)
                    .tint(Theme.ink)
                Text(String(format: widths.wrappedValue[selected.wrappedValue] < 10 ? "%.1f" : "%.0f",
                            widths.wrappedValue[selected.wrappedValue]))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(width: 30)
            }
        }
    }

    // MARK: Bas de l'écran

    @ViewBuilder
    private var bottomOverlay: some View {
        if model.tool == .text, let box = model.selectedBoxBinding {
            TextBoxStyleBar(box: box, onCommit: { model.commit() }, onDelete: { model.deleteSelectedBox() })
                .padding(.bottom, 12)
        } else if !model.pageIDs.isEmpty {
            Button { withAnimation(Motion.snappy) { showPages = true } } label: {
                Text("\(model.currentPage + 1) / \(model.pageIDs.count)")
                    .contentTransition(.numericText())
                    .animation(Motion.snappy, value: model.currentPage)
                    .font(.footnote.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .foregroundStyle(.primary)
            .glassCapsule(interactive: true)
            .padding(.bottom, 10)
        } else {
            VStack(spacing: 10) {
                Text("Carnet vide").font(.headline)
                HStack {
                    Button("Page vierge") { model.addBlankPage(.defaultStyle) }.buttonStyle(.bordered)
                    Button("Scanner une diapo") { if Platform.isMac { showRemoteCapture = true } else { showCapture = true } }.buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.bottom, 200)
        }
    }

    // MARK: Actions

    // MARK: Photo de diapo : rogner / texte / IA

    private func handlePhotoRequest() {
        guard let req = model.photoRequest else { return }
        model.photoRequest = nil
        switch req {
        case .editText(let id):
            photoText = id
        case .crop(let id), .ai(let id):
            guard let p = model.photo(id) else { return }
            let paths = store.paths
            let isCrop: Bool = { if case .crop = req { return true } else { return false } }()
            Task {
                guard let review = await ReviewModel.fromPhoto(p, originalURL: paths.photoOriginal(model.docID, id),
                                                               croppedURL: paths.photoCropped(model.docID, id)) else { return }
                let edit = PhotoEdit(photoID: id, review: review)
                if isCrop { lastEdit = edit; photoEdit = edit } else { lastAI = edit; photoAI = edit }
            }
        }
    }

    /// Le rognage se termine en arrière-plan après la fermeture de l'éditeur : on attend puis on applique.
    private func finishCrop() {
        guard let edit = lastEdit else { return }
        lastEdit = nil
        let original = model.photo(edit.photoID)?.quad
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            var waited = 0
            while (edit.review.isProcessing || edit.review.isRecognizing) && waited < 200 {
                try? await Task.sleep(for: .milliseconds(100)); waited += 1
            }
            if edit.review.quad != original { model.applyRecrop(edit.photoID, from: edit.review) }
        }
    }

    private func finishAI() {
        guard let edit = lastAI else { return }
        lastAI = nil
        model.addAIBlocks(edit.review, below: edit.photoID)
    }

    private func openCurrentPage(showAI: Bool) {
        guard let id = model.currentPageID, let slide = model.slide(id) else { return }
        model.saveNow()
        Task {
            let m = await ReviewModel.fromSlide(slide, store: store, docID: model.docID)
            editing = EditSession(model: m, isNew: false, showAI: showAI)
        }
    }

    /// 🖼 : la galerie dans Sidenotes si l'accès est donné (ou pas encore demandé : on le propose),
    /// sinon le sélecteur d'iOS.
    private func openGallery(asSlides: Bool) {
        let preferSystem = UserDefaults.standard.bool(forKey: GalleryAccess.systemPickerKey)
        if preferSystem || GalleryAccess.state == .denied {
            photoAsImage = !asSlides
            showPhotoPicker = true
        } else {
            gallery = GallerySheet(asSlides: asSlides)
        }
    }

    /// Photos choisies dans la galerie : diapos (rognage + texte), ou images posées en cascade.
    private func insertPicked(_ datas: [Data], asSlides: Bool) {
        for (i, data) in datas.enumerated() {
            if asSlides {
                model.insertCapturedPhoto(data)
            } else if let img = UIImage(data: data) {
                model.insertImage(img, offset: CGFloat(i) * 24)
            }
        }
    }

    private func importPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        let asImage = photoAsImage
        Task {
            defer { photoItem = nil }
            guard let data = try? await item.loadTransferable(type: Data.self) else { return }
            if asImage {
                if let img = UIImage(data: data) { model.insertImage(img) }
            } else {
                model.insertCapturedPhoto(data)          // même traitement qu'une photo prise : rognage + texte
            }
        }
    }

    private func export(_ format: ExportFormat, pages: [UUID]? = nil) {
        guard !exporting else { return }
        model.saveNow()
        exporting = true
        Task {
            do {
                let urls = try await store.export(model.docID, as: format, pages: pages)
                shareItems = ShareItems(urls: urls, previewPDF: format == .pdf)
            } catch {
                exportError = error.localizedDescription
            }
            exporting = false
        }
    }
}

// MARK: - Vue des pages

struct PagesOverview: View {
    let model: NotebookEditorModel
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deleteID: UUID?
    private let columns = [GridItem(.adaptive(minimum: 130), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(Array(model.pageIDs.enumerated()), id: \.element) { index, id in
                        VStack(spacing: 6) {
                            PageThumb(model: model, pageID: id)
                                .aspectRatio(PageMetrics.width / PageMetrics.minHeight, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .stroke(index == model.currentPage ? Color.indigo : Color.gray.opacity(0.3),
                                            lineWidth: index == model.currentPage ? 3 : 0.5))
                                .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                            Text("\(index + 1)").font(.caption.weight(.semibold))
                        }
                        .contentShape(Rectangle())
                        .staggeredAppear(index)
                        .onTapGesture { onSelect(index) }
                        .contextMenu {
                            Button("Dupliquer", systemImage: "plus.square.on.square") { model.duplicatePage(id) }
                            Menu("Papier", systemImage: "doc.text") {
                                ForEach(PaperStyle.allCases) { p in Button(p.label, systemImage: p.icon) { model.setPaper(p, for: id) } }
                            }
                            Button("Supprimer", systemImage: "trash", role: .destructive) { deleteID = id }
                        }
                        .draggable(id.uuidString)
                        .dropDestination(for: String.self) { items, _ in
                            guard let s = items.first, let from = UUID(uuidString: s) else { return false }
                            withAnimation(.snappy) { model.movePage(from, to: id) }
                            return true
                        }
                    }
                }
                .padding(16)
                Text("Maintiens et glisse une page pour la déplacer.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 20)
            }
            .navigationTitle("Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .confirmationDialog("Supprimer cette page ?", isPresented: Binding(get: { deleteID != nil }, set: { if !$0 { deleteID = nil } }),
                                titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) { if let id = deleteID { model.deletePage(id) } }
            }
        }
    }
}

struct PageThumb: View {
    let model: NotebookEditorModel
    let pageID: UUID
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() }
        }
        .task(id: "\(pageID)-\(model.inkVersion)-\(model.slide(pageID)?.version ?? 0)-\(model.richVersion)-\(model.slide(pageID)?.isLandscape ?? false)") {
            // Petite attente : pendant l'écriture, les miniatures ne se recalculent pas à chaque trait.
            if image != nil { try? await Task.sleep(for: .milliseconds(700)) }
            guard !Task.isCancelled else { return }
            image = model.thumbnail(for: pageID)
        }
    }
}

// MARK: - Recherche

struct NotebookSearchView: View {
    let model: NotebookEditorModel
    let onSelect: (Int) -> Void
    @State private var query = ""

    private struct Hit: Identifiable {
        let id: Int
        let snippet: String
    }

    private var hits: [Hit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return model.pageIDs.enumerated().compactMap { i, id in
            guard let slide = model.slide(id) else { return nil }
            let texts = [slide.text] + (model.pagePhotos[id] ?? slide.photos).map(\.text)
                + (model.textBoxes[id] ?? []).map(\.text) + slide.blocks.map(\.text)
            let all = texts.joined(separator: " · ")
            guard let r = all.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            let start = all.index(r.lowerBound, offsetBy: -40, limitedBy: all.startIndex) ?? all.startIndex
            let end = all.index(r.upperBound, offsetBy: 60, limitedBy: all.endIndex) ?? all.endIndex
            let snippet = (start > all.startIndex ? "…" : "") + all[start..<end].replacingOccurrences(of: "\n", with: " ") + (end < all.endIndex ? "…" : "")
            return Hit(id: i, snippet: snippet)
        }
    }

    var body: some View {
        NavigationStack {
            List(hits) { hit in
                Button { onSelect(hit.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Page \(hit.id + 1)").font(.subheadline.bold())
                        Text(hit.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .foregroundStyle(.primary)
            }
            .overlay {
                if query.count >= 2 && hits.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Texte des diapos et zones de texte")
            .navigationTitle("Rechercher")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Partage

struct ShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
    var previewPDF = false
}

/// Feuille de partage iOS : GoodNotes, Fichiers, AirDrop, Mail, Photos (PNG)…
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    var onComplete: (Bool) -> Void = { _ in }
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in onComplete(completed) }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Options de l'outil

/// Options du stylo ou du surligneur : type d'écriture, stabilisation, lignes droites, formes.
private struct ToolOptionsView: View {
    @Bindable var model: NotebookEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.tool == .highlighter {
                Text("Surligneur").font(.headline)
                Picker("Moteur d'écriture", selection: $model.penEngine) {
                    ForEach(PenEngineChoice.allCases) { choice in Text(choice.label).tag(choice) }
                }
                .pickerStyle(.segmented)
                Text("Pointe ronde et transparente. Les passages superposés intensifient la couleur. Maintiens le stylet à la fin d'un trait pour le rendre droit.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label("Opacité", systemImage: "drop.halffull")
                    Spacer()
                    Text("\(Int((model.highlighterOpacity * 100).rounded())) %").monospacedDigit()
                }.font(.subheadline)
                Slider(value: $model.highlighterOpacity, in: 0.1...0.85, step: 0.01)
                    .accessibilityLabel("Opacité du surligneur")
                Toggle(isOn: $model.highlighterStraight) {
                    Label("Lignes droites", systemImage: "line.diagonal")
                }
                StabilizationSlider(value: $model.highlighterStabilization)
                    .disabled(model.highlighterStraight)
                    .opacity(model.highlighterStraight ? 0.4 : 1)
            } else {
                Text("Type d'écriture").font(.headline)
                VStack(spacing: 6) {
                    ForEach(PenStyle.allCases) { style in
                        Button { withAnimation(Motion.snappy) { model.penStyle = style } } label: {
                            HStack(spacing: 12) {
                                ToolIcon(kind: .of(style), hex: model.penColors[model.penColorIndex]).frame(width: 30, height: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(style.label).font(.subheadline.weight(.semibold))
                                    Text(style.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if model.penStyle == style {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.indigo)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .padding(10)
                            .background(model.penStyle == style ? Color.indigo.opacity(0.1) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Divider()
                // Moteur d'écriture : natif de l'iPad, ou moteur maison (lissage en direct).
                VStack(alignment: .leading, spacing: 6) {
                    Label("Moteur d'écriture", systemImage: "scribble.variable").font(.subheadline.weight(.semibold))
                    Picker("Moteur d'écriture", selection: $model.penEngine.animation(Motion.snappy)) {
                        ForEach(PenEngineChoice.allCases) { choice in
                            Text(choice.label).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(model.penEngine == .gpenT ? "GPen T : rendu partagé, stabilisation locale et pointe directe."
                         : "Tracé PencilKit ; GPen T prend le relais pour les réglages personnalisés incompatibles.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                PenInputToggles()
                PressureCurveButton(title: "Courbe de pression du carnet", curve: model.pressureCurve, resetCurve: .storedDefault) {
                    model.setPressureCurve($0)
                }
                StabilizationSlider(value: $model.penStabilization)
                    .disabled(!model.penEngineOn)
                    .opacity(model.penEngineOn ? 1 : 0.4)
                Toggle(isOn: $model.penStraight) { Label("Lignes droites", systemImage: "line.diagonal") }
                Toggle(isOn: $model.dashed) { Label("Pointillés", systemImage: "line.horizontal.3") }
            }
            Toggle(isOn: $model.shapeSnap) { Label("Formes et traits droits (tracer puis maintenir)", systemImage: "triangle") }
        }
        .tint(.indigo)
        .padding(18)
        .frame(width: 320)
    }
}

/// Curseur « Stabilisation du trait » de 0 à 100 %.
private struct StabilizationSlider: View {
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Lissage du trait", systemImage: "scribble.variable").font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Slider(value: $value, in: 0...1, step: 0.05)
            Text("0 % : tracé brut · 100 % : courbes très arrondies. Aucun retard : la pointe reste sous le stylet.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Sur iPhone : les 3 épaisseurs favorites et le curseur de l'épaisseur choisie.
private struct WidthPresetsPicker: View {
    @Binding var widths: [CGFloat]
    @Binding var selected: Int
    let color: Color
    let range: ClosedRange<CGFloat>
    let dot: CGFloat
    var precisePreview = false
    var previewScale: CGFloat = 1

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(widths.indices, id: \.self) { i in
                    let w = widths[i]
                    Circle().fill(color)
                        .frame(width: precisePreview ? min(w * previewScale, 28) : min(4 + w * dot, 22),
                               height: precisePreview ? min(w * previewScale, 28) : min(4 + w * dot, 22))
                        .frame(width: 40, height: 40)
                        .background(selected == i ? Color.primary.opacity(0.12) : .clear, in: Circle())
                        .contentShape(Circle())
                        .onTapGesture { withAnimation(Motion.snappy) { selected = i } }
                        .accessibilityLabel("Épaisseur \(i + 1)")
                }
            }
            .padding(.top, 12)
            WidthSlider(value: $widths[selected], range: range, color: color,
                        previewScale: previewScale, precisePreview: precisePreview)
        }
    }
}

// MARK: - Bulles d'aide

extension View {
    /// Bulle d'aide : appui long sur l'icône (tablette et iPhone, sans survol), survol au pointeur sur iPad.
    func tip(_ title: String, _ detail: String, icon: String) -> some View {
        self
            .help(title)
            .contextMenu {
                Section(title) {
                    Label(detail, systemImage: icon)
                }
            }
    }
}

/// Indicateur « tirer pour créer une page » : l'icône se remplit à mesure qu'on tire.
private struct PullToAddIndicator: View {
    let progress: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.indigo.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: progress)
                    .stroke(Color.indigo, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: progress >= 1 ? "doc.fill.badge.plus" : "doc.badge.plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.indigo)
                    .scaleEffect(0.8 + 0.25 * progress)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 46, height: 46)
            Text(progress >= 1 ? "Relâche pour ajouter une page" : "Tire pour ajouter une page")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(12)
        .glass(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(Motion.snappy, value: progress >= 1)
        .allowsHitTesting(false)
    }
}

/// Désactive le glissement depuis le bord gauche qui ramène à l'accueil, tant que le carnet est ouvert.
private struct BackSwipeBlocker: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            setPopGestures(enabled: false)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            setPopGestures(enabled: true)
        }
        /// Glissement depuis le bord, et (iOS 26) glissement depuis n'importe où sur l'écran.
        private func setPopGestures(enabled: Bool) {
            guard let nav = navigationController else { return }
            nav.interactivePopGestureRecognizer?.isEnabled = enabled
            let key = "interactiveContentPopGestureRecognizer"
            if nav.responds(to: NSSelectorFromString(key)), let g = nav.value(forKey: key) as? UIGestureRecognizer {
                g.isEnabled = enabled
            }
        }
    }
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) {}
}

/// Barres flottantes : gris chaud uni (pas de flou, peu coûteux à afficher) ; coins plus carrés en écriture clavier.
private struct FloatingBarStyle: ViewModifier {
    let keyboard: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: keyboard ? 16 : 22, style: .continuous)
        content
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
            .background(Theme.floating, in: shape)
            .overlay(shape.stroke(Theme.floatingBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
            .environment(\.colorScheme, .light)
    }
}

/// Pression et rotation du stylet, réglables depuis les options du stylo (mêmes réglages que dans Réglages › Pages).
private struct PenInputToggles: View {
    @AppStorage("ink.pressure") private var pressure = true
    @AppStorage("ink.tilt") private var tilt = true
    @AppStorage("ink.scribbleErase") private var scribble = true
    var body: some View {
        Toggle(isOn: $pressure) { Label("Sensibilité à la pression", systemImage: "hand.point.up.left") }
        Toggle(isOn: $tilt) { Label("Détection de la rotation", systemImage: "rotate.3d") }
        Toggle(isOn: $scribble) { Label("Gribouiller pour effacer", systemImage: "scribble") }
    }
}
