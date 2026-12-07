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

