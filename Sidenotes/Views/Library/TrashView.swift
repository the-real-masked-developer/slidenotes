import SwiftUI
import PDFKit
import UniformTypeIdentifiers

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

