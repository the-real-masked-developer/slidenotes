import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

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

