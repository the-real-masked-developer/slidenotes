import SwiftUI
import PDFKit
import UniformTypeIdentifiers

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

