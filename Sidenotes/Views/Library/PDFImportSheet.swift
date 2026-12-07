import SwiftUI
import PDFKit
import UniformTypeIdentifiers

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

