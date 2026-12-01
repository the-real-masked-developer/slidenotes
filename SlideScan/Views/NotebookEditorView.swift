import SwiftUI
import PhotosUI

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
                    select: { open($0) },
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

/// Choisir un carnet à ouvrir dans un nouvel onglet.
private struct NotebookPicker: View {
    let exclude: [UUID]
    let onPick: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var docs: [ScanDocument] {
        store.sortedDocuments
            .filter { !exclude.contains($0.id) }
            .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            .sorted { ($0.favorite ?? false) && !($1.favorite ?? false) }
    }

    var body: some View {
        NavigationStack {
            List(docs) { doc in
                Button { onPick(doc.id) } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4).fill(Color(hex: doc.coverHex ?? Swatches.covers[0]))
                            .frame(width: 26, height: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(doc.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                            Text(doc.updatedAt.formatted(.relative(presentation: .named)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if doc.favorite == true { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    }
                }
            }
            .searchable(text: $query, prompt: "Rechercher un carnet")
            .overlay { if docs.isEmpty { ContentUnavailableView("Aucun autre carnet", systemImage: "books.vertical") } }
            .navigationTitle("Ouvrir dans un onglet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
        }
    }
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
    @State private var exportError: String?
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var editingColor: Int?
    @State private var editingWidth: Int?
    @State private var showPhotoPicker = false
    @State private var showPDFImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photoAsImage = false          // photo : image libre (true) ou diapo à reconnaître (false)
    @State private var showFlashcards = false
    @State private var showPhotoCamera = false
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
    @State private var undoTaps = 0
    @State private var redoTaps = 0
    @Namespace private var toolNS

    private var title: String { model.document?.title ?? "" }
    private var compact: Bool { hSize == .compact }

    var body: some View {
        ZStack(alignment: .top) {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            NotebookCanvas(model: model, topInset: chromeHeight + 10)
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
                floatingBar
            }
            .background(GeometryReader { g in
                Color.clear.preference(key: ChromeHeightKey.self, value: g.frame(in: .global).maxY)
            })
        }
        .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        .overlay(alignment: .top) {
            if let t = model.toast {
                Text(t).font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassCapsule()
                    .padding(.top, chromeHeight + 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { model.toast = nil }
                    }
            }
        }
        .animation(.snappy, value: model.toast)
        .fullScreenCover(isPresented: $showPhotoCamera) {
            CaptureView(docID: model.docID, onCapture: { data in model.insertCapturedPhoto(data) }).environment(store)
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
                               if session.isNew {
                                   store.addSlide(to: model.docID, model: session.model, after: model.currentPageID)
                               } else {
                                   store.updateSlide(in: model.docID, model: session.model)
                               }
                               editing = nil
                           })
        }
        .overlay(alignment: .topLeading) {
            // Volet des pages, à gauche, sous la barre fixe.
            if showPages {
                PagesSidebar(model: model,
                             onSelect: { index in
                                 model.scrollTo(index)
                                 if compact { withAnimation(Motion.snappy) { showPages = false } }
                             },
                             onExport: { format, pages in export(format, pages: pages) },
                             onClose: { withAnimation(Motion.snappy) { showPages = false } })
                    .padding(.top, headerHeight)
                    .ignoresSafeArea()
                    .transition(.move(edge: .leading))
            }
        }
        .overlay(alignment: model.layoutHorizontal ? .trailing : .bottom) {
            if model.pullProgress > 0 { PullToAddIndicator(progress: model.pullProgress).padding(24) }
        }
        .animation(Motion.snappy, value: model.pullProgress > 0)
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
            ShareSheet(items: item.urls) { completed in
                if completed { store.markExported(item.slideIDs, in: model.docID) }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .fileImporter(isPresented: $showPDFImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { model.insertPDF(from: url) }
        }
        .onChange(of: photoItem) { _, item in importPhoto(item) }
        .alert("Renommer le carnet", isPresented: $renaming) {
            TextField("Titre", text: $newTitle)
            Button("Annuler", role: .cancel) {}
            Button("OK") { store.rename(model.docID, to: newTitle) }
        }
        .alert("Export impossible", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(exportError ?? "") }
        .confirmationDialog("Supprimer cette page ?", isPresented: $confirmDeletePage, titleVisibility: .visible) {
            Button("Supprimer la page", role: .destructive) {
                if let id = model.currentPageID { model.deletePage(id) }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.saveNow() } }
        .onAppear { store.openNotebookID = model.docID }
        .onDisappear {
            model.leave()
            if store.openNotebookID == model.docID { store.openNotebookID = nil }
        }
        .task {
            // Synchro en direct avec l'autre appareil (toutes les 4 s).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if scenePhase == .active { model.pollRemote() }
            }
        }
    }

    // MARK: Barre du haut (fixe)

    private var header: some View {
        VStack(spacing: 2) {
            if tabs.ids.count > 1 || !compact { tabStrip }
            topBar
            toolsRow
        }
        .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(.bar, ignoresSafeAreaEdges: .top)
        .overlay(alignment: .bottom) { Divider() }
        .background(GeometryReader { g in
            Color.clear.preference(key: HeaderHeightKey.self, value: g.frame(in: .global).maxY)
        })
    }

    /// Onglets des carnets ouverts (barre fixe).
    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tabs.ids, id: \.self) { id in
                    let on = id == tabs.active
                    let doc = store.document(id)
                    HStack(spacing: 6) {
                        Circle().fill(Color(hex: doc?.coverHex ?? Swatches.covers[0])).frame(width: 8, height: 8)
                        Text(doc?.title ?? "Carnet").font(.caption.weight(on ? .semibold : .regular)).lineLimit(1)
                            .frame(maxWidth: 160)
                        if tabs.ids.count > 1 {
                            Button { tabs.close(id) } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 16, height: 16)
                                    .background(Color.primary.opacity(0.08), in: Circle())
                            }
                            .accessibilityLabel("Fermer l'onglet")
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(on ? Color.primary.opacity(0.1) : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                    .onTapGesture { if !on { model.saveNow(); tabs.select(id) } }
                }
                Button { model.saveNow(); tabs.add() } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                }
                .accessibilityLabel("Ouvrir un autre carnet dans un onglet")
                .tip("Nouvel onglet", "Ouvre un autre carnet à côté, pour passer de l'un à l'autre.", icon: "plus")
            }
            .padding(.horizontal, 4)
        }
        .frame(height: 30)
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            iconButton("chevron.left", label: "Retour", tip: "Revenir à la bibliothèque (tout est enregistré).") {
                model.saveNow(); dismiss()
            }
            iconButton("sidebar.left", label: "Pages",
                       tip: "Volet des pages : aller à une page, sélectionner, exporter, pivoter, réorganiser.") {
                withAnimation(Motion.snappy) { showPages.toggle() }
            }
            if !compact {
                iconButton("magnifyingglass", label: "Rechercher", tip: "Chercher un mot dans le texte des diapos et des notes.") {
                    showSearch = true
                }
            }
            Spacer(minLength: 4)
            Button { newTitle = title; renaming = true } label: {
                VStack(spacing: 0) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !model.othersEditing.isEmpty {
                        Label("Aussi ouvert sur l'\(model.othersEditing[0])", systemImage: "dot.radiowaves.left.and.right")
                            .symbolEffect(.variableColor.iterative, options: .repeat(2), value: model.othersEditing)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .font(.system(size: 10, weight: .medium)).foregroundStyle(.green).lineLimit(1)
                    }
                }
            }
            .foregroundStyle(.primary)
            Spacer(minLength: 4)
            galleryMenu
            addMenu
            Button { model.saveNow(); showPhotoCamera = true } label: {
                Image(systemName: "camera.fill").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(Color.indigo, in: Circle())
            }
            .accessibilityLabel("Photographier une diapo sur cette page")
            .buttonStyle(PressStyle())
            .tip("Photographier une diapo", "La diapo est rognée, son texte est lu et elle arrive sur la page.", icon: "camera.fill")
            moreMenu
        }
    }

    private func iconButton(_ icon: String, label: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(width: 38, height: 38)
        }
        .accessibilityLabel(label)
        .buttonStyle(PressStyle())
        .tip(label, tip, icon: icon)
    }

    private var galleryMenu: some View {
        Menu {
            Section("Depuis la galerie photo") {
                Button("Diapo (texte lu + notes)", systemImage: "text.viewfinder") {
                    model.saveNow(); photoAsImage = false; showPhotoPicker = true
                }
                Button("Image simple", systemImage: "photo") { photoAsImage = true; showPhotoPicker = true }
            }
        } label: {
            Image(systemName: "photo.on.rectangle").font(.system(size: 17, weight: .medium)).frame(width: 38, height: 38)
        }
        .accessibilityLabel("Ajouter une photo de la galerie")
    }

    private var addMenu: some View {
        Menu {
            Section("Ajouter une page après celle-ci") {
                ForEach(PaperStyle.allCases) { p in
                    Button("Page \(p.label.lowercased())", systemImage: p.icon) { model.addBlankPage(p) }
                }
                Menu("Autre papier", systemImage: "square.stack") {
                    ForEach(PaperTone.allCases) { t in
                        Menu(t.label) {
                            ForEach(PaperStyle.allCases) { p in
                                Button(p.label, systemImage: p.icon) { model.addBlankPage(p, tone: t) }
                            }
                        }
                    }
                }
            }
            Section("Sur cette page") {
                Button("Photo d'une diapo", systemImage: "camera.fill") { model.saveNow(); showPhotoCamera = true }
                Button("Diapo depuis la galerie", systemImage: "photo") {
                    model.saveNow(); photoAsImage = false; showPhotoPicker = true
                }
                Button("Image (sans texte)", systemImage: "photo.badge.plus") {
                    photoAsImage = true; showPhotoPicker = true
                }
            }
            Section("Document") {
                Button("Importer un PDF (après cette page)", systemImage: "doc.richtext") { showPDFImporter = true }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).frame(width: 38, height: 38)
        }
        .accessibilityLabel("Ajouter une page")
    }

    private var moreMenu: some View {
        Menu {
            Section("Cette page") {
                Button("Assistant IA", systemImage: "sparkles") { openCurrentPage(showAI: true) }
                if model.currentPageID.flatMap(model.slide)?.hasPhoto == true {
                    Button("Texte & rognage de la diapo", systemImage: "text.viewfinder") { openCurrentPage(showAI: false) }
                } else {
                    Button("Texte de la page", systemImage: "text.alignleft") { openCurrentPage(showAI: false) }
                }
                Menu("Papier de la page", systemImage: "doc.text") {
                    Section("Motif") {
                        ForEach(PaperStyle.allCases) { p in
                            Button(p.label, systemImage: p.icon) { if let id = model.currentPageID { model.setPaper(p, for: id) } }
                        }
                    }
                    Section("Teinte") {
                        ForEach(PaperTone.allCases) { t in
                            Button(t.label) { if let id = model.currentPageID { model.setPaper(nil, tone: t, for: id) } }
                        }
                    }
                }
                Button("Dupliquer la page", systemImage: "plus.square.on.square") {
                    if let id = model.currentPageID { model.duplicatePage(id) }
                }
                Button("Supprimer la page", systemImage: "trash", role: .destructive) { confirmDeletePage = true }
            }
            Section {
                Button("Flashcards", systemImage: "rectangle.on.rectangle.angled") { model.saveNow(); showFlashcards = true }
                Toggle("Page de couverture", systemImage: "book.closed", isOn: Binding(
                    get: { store.hasCoverPage(model.docID) },
                    set: { on in model.saveNow(); store.setCoverPage(on, for: model.docID); model.reload() }))
            }
            Section("Vers GoodNotes") {
                Button("Nouvelles pages (\(store.newPagesCount(model.docID)))", systemImage: "square.and.arrow.up") {
                    export(.pdf, onlyNew: true)
                }
                .disabled(store.newPagesCount(model.docID) == 0)
                Button("Tout le carnet en PDF", systemImage: "doc.richtext") { export(.pdf) }
            }
            Section("Autres exports") {
                Button(ExportFormat.native.label, systemImage: ExportFormat.native.icon) { export(.native) }
                Button(ExportFormat.png.label, systemImage: ExportFormat.png.icon) { export(.png) }
            }
            Section("Affichage") {
                Picker(selection: Binding(get: { model.horizontalScroll }, set: { model.horizontalScroll = $0 })) {
                    Label("Vertical", systemImage: "arrow.up.and.down").tag(false)
                    Label("Horizontal", systemImage: "arrow.left.and.right").tag(true)
                } label: { Label("Défilement des pages", systemImage: "scroll") }
                .pickerStyle(.menu)
                if let id = model.currentPageID, model.slide(id)?.isCover == false {
                    let land = model.slide(id)?.isLandscape ?? false
                    Button(land ? "Passer la page en portrait" : "Passer la page en paysage",
                           systemImage: land ? "rectangle.portrait" : "rectangle") {
                        model.setLandscape(!land, pages: [id])
                    }
                }
                Button("Ouvrir un autre carnet (onglet)", systemImage: "plus.rectangle.on.rectangle") {
                    model.saveNow(); tabs.add()
                }
            }
            Section {
                if compact { Button("Rechercher", systemImage: "magnifyingglass") { showSearch = true } }
                Toggle("Dessiner avec le doigt", systemImage: "hand.draw", isOn: $model.fingerDrawing)
                Button("Renommer le carnet", systemImage: "pencil") { newTitle = title; renaming = true }
            }
        } label: {
            Group {
                if exporting { ProgressView() } else { Image(systemName: "ellipsis.circle").font(.system(size: 18, weight: .medium)) }
            }
            .frame(width: 38, height: 38)
        }
        .accessibilityLabel("Plus")
    }

    // MARK: Outils (barre fixe)

    private var toolsRow: some View {
        HStack(spacing: 2) {
            ForEach(EditorTool.allCases, id: \.self) { t in
                Button {
                    // 2e toucher sur le stylo ou le surligneur : ses options (type, stabilisation…).
                    if model.tool == t && (t == .pen || t == .highlighter) {
                        showToolOptions = true
                    } else {
                        withAnimation(Motion.snappy) { model.tool = t }
                    }
                } label: {
                    Image(systemName: t == .pen ? model.penStyle.icon
                          : (t == .text && model.currentIsKeyboard ? "keyboard" : t.icon))
                        .font(.system(size: 18, weight: model.tool == t ? .bold : .regular))
                        .foregroundStyle(model.tool == t ? Color.white : Color.primary)
                        .frame(width: 44, height: 34)
                        .background {
                            // La pastille de l'outil actif glisse d'un outil à l'autre.
                            if model.tool == t {
                                RoundedRectangle(cornerRadius: 10).fill(Color.indigo)
                                    .matchedGeometryEffect(id: "tool", in: toolNS)
                            }
                        }
                        .bounce(on: model.tool == t)
                }
                .accessibilityLabel(t.label)
                .tip(t.label, t.tip, icon: t.icon)
            }
        }
        .animation(Motion.snappy, value: model.tool)
    }

    // MARK: Barre flottante (propriétés de l'outil + annuler/rétablir)

    private var floatingBar: some View {
        HStack(spacing: 2) {
            Button { undoTaps += 1; withAnimation(Motion.snappy) { model.undo() } } label: {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34).bounce(on: undoTaps)
            }
            .accessibilityLabel("Annuler").buttonStyle(PressStyle()).disabled(!model.canUndo && !model.textEditing)
            .tip("Annuler", "Défait la dernière action.", icon: "arrow.uturn.backward")
            Button { redoTaps += 1; withAnimation(Motion.snappy) { model.redo() } } label: {
                Image(systemName: "arrow.uturn.forward").font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34).bounce(on: redoTaps)
            }
            .accessibilityLabel("Rétablir").buttonStyle(PressStyle()).disabled(!model.canRedo && !model.textEditing)
            .tip("Rétablir", "Refait l'action annulée.", icon: "arrow.uturn.forward")
            Divider().frame(height: 24).padding(.horizontal, 4)
            toolProperties
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                .id(model.tool)
        }
        .animation(Motion.snappy, value: model.tool)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
        .glassCapsule()
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private var toolProperties: some View {
        switch model.tool {
        case .hand:
            hint("Un doigt pour défiler, deux pour zoomer")
        case .pen:
            toolOptionsButton(icon: model.penStyle.icon, color: Color(hex: model.penColors[model.penColorIndex]),
                              label: model.penStyle.label)
            colorPresets($model.penColors, selected: $model.penColorIndex, tag: 0)
            widthPresets($model.penWidths, selected: $model.penWidthIndex, color: Color(hex: model.penColors[model.penColorIndex]),
                         range: model.penWidthRange, dot: 1.2, tag: 0)
        case .highlighter:
            toolOptionsButton(icon: "highlighter", color: Color(hex: model.highlighterColors[model.highlighterColorIndex]),
                              label: "Surligneur")
            colorPresets($model.highlighterColors, selected: $model.highlighterColorIndex, tag: 10)
            widthPresets($model.highlighterWidths, selected: $model.highlighterWidthIndex,
                         color: Color(hex: model.highlighterColors[model.highlighterColorIndex]),
                         range: NotebookEditorModel.highlighterWidthRange, dot: 0.6, tag: 10)
        case .eraser:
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
            Picker("Lasso", selection: $model.lassoShape) {
                ForEach(LassoShape.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 190)
            if !compact { hint("Les coins redimensionnent sans changer l'épaisseur") }
        case .text:
            if model.currentIsKeyboard {
                RichTextToolbar(model: model)          // barre d'outils clavier
            } else {
                hint("Touche la page pour écrire")
            }
        }
    }

    /// Icône de l'outil, à gauche des couleurs : ouvre ses options (type d'écriture, stabilisation…).
    private func toolOptionsButton(icon: String, color: Color, label: String) -> some View {
        Button { showToolOptions = true } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .heavy)).foregroundStyle(.secondary)
                        .padding(3)
                }
        }
        .accessibilityLabel("Options : \(label)")
        .tip(label, "Touche pour changer le type d'écriture et la stabilisation du trait.", icon: icon)
        .popover(isPresented: $showToolOptions) {
            ToolOptionsView(model: model)
                .presentationCompactAdaptation(.popover)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 6)
    }

    /// 8 couleurs favorites, défilables : toucher = choisir ; toucher à nouveau = modifier la couleur.
    private func colorPresets(_ colors: Binding<[String]>, selected: Binding<Int>, tag: Int) -> some View {
        let slot: CGFloat = compact ? 27 : 31
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(colors.wrappedValue.indices, id: \.self) { i in
                    Circle()
                        .fill(Color(hex: colors.wrappedValue[i]))
                        .frame(width: slot - 9, height: slot - 9)
                        .overlay(Circle().stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
                        .overlay(Circle().stroke(Color.primary, lineWidth: selected.wrappedValue == i ? 2 : 0).padding(-3))
                        .scaleEffect(selected.wrappedValue == i ? 1.06 : 1)
                        .animation(Motion.bouncy, value: selected.wrappedValue)
                        .frame(width: slot, height: 34)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if selected.wrappedValue == i { editingColor = tag + i } else { selected.wrappedValue = i }
                        }
                        .popover(isPresented: Binding(get: { editingColor == tag + i },
                                                      set: { if !$0 { editingColor = nil } })) {
                            ColorPaletteView(hex: colors[i])
                                .presentationCompactAdaptation(.popover)
                        }
                        .accessibilityLabel("Couleur \(i + 1)")
                        .accessibilityHint("Touche à nouveau pour la modifier")
                }
            }
        }
        .frame(maxWidth: slot * CGFloat(min(colors.wrappedValue.count, 8)))
        .layoutPriority(-1)
    }

    /// 3 épaisseurs favorites : toucher = choisir ; toucher à nouveau = curseur pour l'ajuster (mémorisé).
    /// Sur iPhone, une seule pastille (l'épaisseur active) ouvre les trois choix + le curseur.
    @ViewBuilder
    private func widthPresets(_ widths: Binding<[CGFloat]>, selected: Binding<Int>, color: Color,
                              range: ClosedRange<CGFloat>, dot: CGFloat, tag: Int) -> some View {
        if compact {
            let w = widths.wrappedValue[selected.wrappedValue]
            Circle().fill(color)
                .frame(width: min(4 + w * dot, 22), height: min(4 + w * dot, 22))
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
                .onTapGesture { editingWidth = tag + 9 }
                .popover(isPresented: Binding(get: { editingWidth == tag + 9 }, set: { if !$0 { editingWidth = nil } })) {
                    WidthPresetsPicker(widths: widths, selected: selected, color: color, range: range, dot: dot)
                        .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel("Épaisseur")
        } else {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let w = widths.wrappedValue[i]
                    Circle()
                        .fill(color)
                        .frame(width: min(4 + w * dot, 22), height: min(4 + w * dot, 22))
                        .frame(width: 32, height: 32)
                        .background(selected.wrappedValue == i ? Color.primary.opacity(0.12) : .clear, in: Circle())
                        .contentShape(Circle())
                        .animation(Motion.snappy, value: w)
                        .onTapGesture {
                            if selected.wrappedValue == i { editingWidth = tag + i } else { selected.wrappedValue = i }
                        }
                        .popover(isPresented: Binding(get: { editingWidth == tag + i }, set: { if !$0 { editingWidth = nil } })) {
                            WidthSlider(value: widths[i], range: range, color: color)
                                .presentationCompactAdaptation(.popover)
                        }
                        .accessibilityLabel("Épaisseur \(i + 1)")
                        .accessibilityHint("Touche à nouveau pour l'ajuster")
                }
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
                    Button("Scanner une diapo") { showCapture = true }.buttonStyle(.borderedProminent)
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

    private func export(_ format: ExportFormat, onlyNew: Bool = false, pages: [UUID]? = nil) {
        model.saveNow()
        exporting = true
        Task {
            do {
                let result = try await store.export(model.docID, as: format, onlyNew: onlyNew, pages: pages)
                shareItems = ShareItems(urls: result.urls, slideIDs: result.slideIDs)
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
                            HStack(spacing: 4) {
                                Text("\(index + 1)").font(.caption.weight(.semibold))
                                if model.slide(id)?.exportedAt == nil {
                                    Circle().fill(.green).frame(width: 6, height: 6).accessibilityLabel("Pas encore envoyée")
                                }
                            }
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
    var slideIDs: [UUID] = []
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
                StabilizationSlider(value: $model.highlighterStabilization)
                    .disabled(model.highlighterStraight)
                    .opacity(model.highlighterStraight ? 0.4 : 1)
                Toggle(isOn: $model.highlighterStraight) {
                    Label("Lignes droites", systemImage: "line.diagonal")
                }
            } else {
                Text("Type d'écriture").font(.headline)
                VStack(spacing: 6) {
                    ForEach(PenStyle.allCases) { style in
                        Button { withAnimation(Motion.snappy) { model.penStyle = style } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: style.icon).font(.system(size: 18)).frame(width: 28)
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
                StabilizationSlider(value: $model.penStabilization)
                Toggle(isOn: $model.dashed) { Label("Pointillés", systemImage: "line.horizontal.3") }
            }
            Toggle(isOn: $model.shapeSnap) { Label("Formes (tracer puis maintenir)", systemImage: "triangle") }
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
                Label("Stabilisation du trait", systemImage: "scribble.variable").font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Slider(value: $value, in: 0...1, step: 0.05)
            Text("0 % : trait brut · plus haut : trait plus lisse et régulier")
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

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { i in
                    let w = widths[i]
                    Circle().fill(color)
                        .frame(width: min(4 + w * dot, 22), height: min(4 + w * dot, 22))
                        .frame(width: 40, height: 40)
                        .background(selected == i ? Color.primary.opacity(0.12) : .clear, in: Circle())
                        .contentShape(Circle())
                        .onTapGesture { withAnimation(Motion.snappy) { selected = i } }
                        .accessibilityLabel("Épaisseur \(i + 1)")
                }
            }
            .padding(.top, 12)
            WidthSlider(value: $widths[selected], range: range, color: color)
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
