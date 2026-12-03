import SwiftUI
import PDFKit

/// Prévisualise le fichier réellement généré, sans le recalculer au partage.
struct PDFExportPreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false
    @State private var document: PDFDocument?

    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    PDFExportCanvas(document: document)
                } else {
                    ContentUnavailableView("PDF indisponible", systemImage: "doc.badge.ellipsis",
                                           description: Text("Le fichier généré n’a pas pu être ouvert."))
                }
            }
            .navigationTitle("Aperçu PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { sharing = true } label: {
                        Label("Partager", systemImage: "square.and.arrow.up")
                    }
                    .disabled(document == nil)
                }
            }
            .sheet(isPresented: $sharing) {
                ShareSheet(items: [url])
            }
            .onAppear {
                if document == nil { document = PDFDocument(url: url) }
            }
        }
    }
}

private struct PDFExportCanvas: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .secondarySystemBackground
        view.document = document
        view.autoScales = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
            view.autoScales = true
        }
    }
}
