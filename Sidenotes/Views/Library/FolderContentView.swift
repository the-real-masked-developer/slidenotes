import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct FolderContentView: View {
    let folderID: UUID?
    @Binding var path: [LibraryRoute]
    var zoom: Namespace.ID
    @Environment(LibraryStore.self) var store
    /// Fenêtre « Nouveau carnet » : ouverte AVEC son réglage (cours ou non, dossier), pour qu'elle ne démarre
    /// jamais avec l'ancienne valeur (piège de SwiftUI quand on change un réglage et ouvre la fenêtre d'un même geste).
    struct NewNotebookRequest: Identifiable {
        let id = UUID()
        var asCourse = false
        var folder: LibraryFolder? = nil
    }
    @State var newNotebookRequest: NewNotebookRequest?
    @State var createdNotebookRoute: [LibraryRoute]?
    @State var editingFolder: LibraryFolder?
    @State var renameID: UUID?
    @State var renameText = ""
    @State var deleteDocID: UUID?
    @State var deleteFolderID: UUID?
    @State var moving: MoveItem?
    @State var coverEditing: CoverEditTarget?
    @State var showSettings = false
    @State var dataFolderError: String?
    @State var showImporter = false
    @State var importIsPDF = false      // type du fichier attendu par le sélecteur (gardé après sa fermeture)
    @State var showFlashcardsHub = false
    // Sélection multiple (appui long)
    @State var selecting = false
    @State var selectedDocs: Set<UUID> = []
    @State var selectedFolders: Set<UUID> = []
    @State var suppressTapUntil = Date.distantPast   // le toucher qui suit un appui long est ignoré
    @State var confirmDeleteSelection = false
    @State var movingSelection = false
    @State var showPDFImporter = false
    @State var pdfToImport: PDFImportItem?
    // Glisser-déposer : carnet ou dossier maintenu, position du doigt, cadres des dossiers (cibles).
    @State var dragItem: MoveItem?
    @State var liftedID: UUID?           // élément soulevé par l'appui long en cours
    @State var dragPoint: CGPoint = .zero
    @State var dropFrames: [UUID: CGRect] = [:]
    @State var sweepFrames: [UUID: CGRect] = [:]
    @State var sweepActive = false
    @GestureState var liftActive = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    static let trashDrop = UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!
    static let parentDrop = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

    struct MoveItem: Identifiable {
        enum Kind { case document, folder }
        let id: UUID
        let kind: Kind
    }

    static var coverColors: [String] { Swatches.covers }
    static var coverNames: [String] { Swatches.coverNames }
    let columns = [GridItem(.adaptive(minimum: 140), spacing: 20)]

    var folder: LibraryFolder? { folderID.flatMap { store.folder(id: $0) } }
    var subfolders: [LibraryFolder] { store.subfolders(of: folderID) }
    var docs: [ScanDocument] { store.documents(in: folderID) }

    /// Résumé accessible des propriétés réellement enregistrées, sans modifier l'apparence de la tuile.
    func notebookDescription(_ doc: ScanDocument) -> String {
        var parts = [doc.lectureTemplate == nil ? "Carnet libre" : "Cours avec diapos"]
        if let page = doc.slides.first(where: { !$0.isCover }) {
            let paper = PaperSpec.of(page, in: doc)
            parts += [paper.style.label, paper.tone.label,
                      page.lecture?.landscape == true || (page.lecture == nil && (page.landscape ?? doc.landscape ?? false)) ? "Paysage" : "Portrait"]
            if let template = page.lecture { parts.append("\(template.count) diapos par page") }
        }
        if doc.slides.contains(where: { $0.isCover }) {
            parts.append("Avec couverture")
            if let i = Swatches.covers.firstIndex(of: doc.coverHex ?? ""), Swatches.coverNames.indices.contains(i) {
                parts.append(Swatches.coverNames[i])
            }
            parts.append((doc.coverStyle.flatMap(CoverStyle.init(rawValue:)) ?? .classic).label)
            parts.append(doc.coverLabel.flatMap(CoverLabel.init(rawValue:))?.label ?? "Auto")
            parts.append(NoteFonts.label(doc.coverFont ?? "system-serif"))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        AnyView(
            libraryImporter
            .alert("Renommer", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
                TextField("Titre", text: $renameText)
                Button("Annuler", role: .cancel) {}
                Button("OK") { if let id = renameID { store.rename(id, to: renameText) } }
            }
            .alert("Mettre ce carnet à la corbeille ?",
                   isPresented: Binding(get: { deleteDocID != nil }, set: { if !$0 { deleteDocID = nil } })) {
                Button("Annuler", role: .cancel) {}
                Button("Mettre à la corbeille", role: .destructive) { if let id = deleteDocID { store.deleteDocument(id) } }
            } message: {
                Text("Tu pourras le restaurer pendant \(LibraryStore.trashDays) jours.")
            }
            .alert("Supprimer ce dossier ?",
                   isPresented: Binding(get: { deleteFolderID != nil }, set: { if !$0 { deleteFolderID = nil } })) {
                Button("Annuler", role: .cancel) {}
                Button("Supprimer le dossier", role: .destructive) { if let id = deleteFolderID { store.deleteFolder(id) } }
            } message: {
                Text("Son contenu n'est pas supprimé : il remonte d'un niveau.")
            }
        )
    }

}
