import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// Choisir un carnet à ouvrir dans un nouvel onglet : on parcourt dossiers et sous-dossiers,
/// on cherche partout, ou on importe directement un PDF depuis Fichiers.
struct NotebookPicker: View {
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

