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

