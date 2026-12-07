import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension UTType {
    /// Format natif : un cahier complet, réimportable et modifiable.
    static let sidenotes = UTType(exportedAs: "com.monnom.sidenotes.notebook")
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case native, pdf, png, goodnotes
    var id: String { rawValue }
    var label: String {
        switch self {
        case .native: return "Cahier Sidenotes (modifiable)"
        case .pdf: return "PDF"
        case .png: return "Images PNG"
        case .goodnotes: return "Goodnotes (bêta)"
        }
    }
    var icon: String {
        switch self {
        case .native: return "square.and.pencil"
        case .pdf: return "doc.richtext"
        case .png: return "photo.on.rectangle"
        case .goodnotes: return "book.closed"
        }
    }
}

/// Archive du format natif : le document + tous ses fichiers (encodés en base64 dans le JSON).
struct NotebookArchive: Codable {
    var format = "sidenotes-notebook"
    var version = 1
    var document: ScanDocument
    var files: [String: Data]
}



/// Notes d'une page à enregistrer.
struct PageNotes {
    var drawing: PKDrawing
    var boxes: [TextBox]
    var images: [PageImage]
    var photos: [SlidePhoto]
    var inkDirty = true          // faux : encre identique au dernier enregistrement (rien à sérialiser)
}

