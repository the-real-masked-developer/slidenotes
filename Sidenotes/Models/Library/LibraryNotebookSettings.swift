import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Réglages du carnet (onglets, volet des pages, accueil)

    /// Type de page par défaut du carnet : utilisé par toutes les nouvelles pages.
    func setDefaultPaperStyle(_ paper: PaperStyle, for docID: UUID) {
        guard let i = index(docID), documents[i].defaultPaper != paper.rawValue else { return }
        var next = documents[i]
        next.rememberPaperForNewPages(paper)
        documents[i] = next
        persist(i)
    }

    /// Pivote des pages (portrait / paysage) ; l'orientation est retenue pour les nouvelles pages du carnet.
    func setLandscape(_ on: Bool, pages: [UUID], in docID: UUID) {
        guard let i = index(docID) else { return }
        for j in documents[i].slides.indices where pages.contains(documents[i].slides[j].id) && !documents[i].slides[j].isCover {
            documents[i].slides[j].landscape = on
        }
        documents[i].landscape = on
        persist(i)
    }

    /// Mode cours : modèle des nouvelles pages à cadres de ce carnet.
    func setNotebookTypography(font: String?, size: CGFloat?, for docID: UUID) {
        guard let i = index(docID), !newerFormat.contains(docID) else { return }
        var changed = false
        if let font, !font.isEmpty, documents[i].typingFont != font {
            documents[i].typingFont = font; changed = true
        }
        if let size, size.isFinite {
            let bounded = min(96, max(6, size))
            if documents[i].typingSize != bounded { documents[i].typingSize = bounded; changed = true }
        }
        if changed { persist(i) }
    }

    func setPressureCurve(_ curve: PressureCurve, for docID: UUID) {
        guard let i = index(docID), documents[i].pressureCurve != curve.values else { return }
        documents[i].pressureCurve = curve.values
        persist(i)
    }

    func setLectureNoteAppearance(_ appearance: LectureNoteAppearance, for docID: UUID) {
        guard let i = index(docID), !newerFormat.contains(docID),
              documents[i].lectureNoteAppearance != appearance else { return }
        documents[i].lectureNoteAppearance = appearance
        persist(i)
    }

    func setLectureNoteOverride(_ appearance: LectureNoteOverride?, region: Int, page: UUID, in docID: UUID) {
        guard let i = index(docID), !newerFormat.contains(docID),
              let j = documents[i].slides.firstIndex(where: { $0.id == page }),
              documents[i].slides[j].lecture?.noteRegions.indices.contains(region) == true else { return }
        var values = documents[i].slides[j].lectureNoteOverrides ?? [:]
        guard values[region] != appearance else { return }
        values[region] = appearance
        documents[i].slides[j].lectureNoteOverrides = values.isEmpty ? nil : values
        persist(i)
    }

    func setLectureTemplate(_ template: LectureTemplate?, for docID: UUID) {
        guard let i = index(docID), documents[i].lectureTemplate != template else { return }
        documents[i].lectureTemplate = template
        persist(i)
    }

    /// Arrêt du mode cours : seule la page affichée devient normale. Les autres pages et leurs objets restent intacts.
    @discardableResult
    func stopLecture(at page: UUID?, in docID: UUID) -> Bool {
        guard let i = index(docID), !newerFormat.contains(docID) else { return false }
        documents[i].lectureTemplate = nil
        if let page, let j = documents[i].slides.firstIndex(where: { $0.id == page && $0.lecture != nil }) {
            documents[i].slides[j].lecture = nil
            for k in documents[i].slides[j].photos.indices {
                documents[i].slides[j].photos[k].slot = nil
            }
        }
        persist(i)
        return true
    }

    /// Carnet créé « Cours avec diapos » : modèle du mode cours, et sa première page devient une page à cadres.
    func startLectureNotebook(_ docID: UUID, template: LectureTemplate, appearance: LectureNoteAppearance = LectureTemplate.legacyNoteAppearance) {
        guard let i = index(docID) else { return }
        documents[i].lectureTemplate = template
        documents[i].lectureNoteAppearance = appearance
        if let k = documents[i].slides.firstIndex(where: { !$0.isCover }) {
            documents[i].slides[k].lecture = template
            documents[i].slides[k].landscape = template.landscape ? true : nil
            if documents[i].slides[k].paper == PaperStyle.keyboard.rawValue { documents[i].slides[k].paper = PaperStyle.lined.rawValue }
        }
        persist(i)
    }

    /// Mode cours : nouvelle page à cadres (orientation du modèle, sans changer celle du carnet).
    func addLecturePage(to docID: UUID, after: UUID?, template: LectureTemplate, paper: PaperStyle) -> UUID? {
        guard let i = index(docID) else { return nil }
        var slide = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false, text: "",
                          ocrText: "", createdAt: .now, version: 0, paper: paper.rawValue)
        slide.landscape = template.landscape ? true : nil
        slide.lecture = template
        documents[i].slides.insert(slide, at: insertionIndex(i, after: after))
        persist(i)
        return slide.id
    }

    /// Mode cours : mise en page des fiches diapo (« stack » / « side »).
    func setLectureLayout(_ layout: String, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].lectureLayout = layout
        persist(i)
    }

    /// Texte lu affiché sous la photo, pour ce carnet.
    func setShowSlideText(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].showSlideText = on
        persist(i)
    }

    /// Garder le texte des schémas, pour ce carnet.
    func setSchemaText(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].schemaText = on
        persist(i)
    }

    /// Notes de l'IA dans le volet à côté de la page.
    func setAIInPanel(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].aiInPanel = on
        persist(i)
    }

    /// Volet IA d'une page : ajoute un message (question ou réponse), enregistré et synchronisé avec la page.
    func appendChat(_ message: AIChatMessage, page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].aiChat = (documents[i].slides[j].aiChat ?? []) + [message]
        persist(i)
    }

    func clearChat(page slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].aiChat = nil
        persist(i)
    }

    /// Notes de l'IA automatiques après une photo, pour ce carnet seulement.
    func setAINotes(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].aiNotes = on
        persist(i)
    }

    func setKeyboardFingerLasso(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].keyboardFingerLasso = on
        persist(i)
    }

    func setHorizontal(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].horizontal = on
        persist(i)
    }

    func setFavorite(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].favorite = on
        persist(i)
    }

    func setFolderFavorite(_ on: Bool, for folderID: UUID) {
        guard let i = folderRecords.firstIndex(where: { $0.id == folderID }), !folderIsTrashed(folderID) else { return }
        folderRecords[i].favorite = on
        saveFolders()
    }

    var favoriteDocuments: [ScanDocument] { sortedDocuments.filter { $0.favorite == true } }
    var favoriteFolders: [LibraryFolder] { folders.filter { $0.favorite == true }.sorted { $0.name < $1.name } }

    func setCoverStyle(_ style: String, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].coverStyle = style
        persist(i)
    }

    /// Photo demandée à un autre appareil (nil : aucune ou traitée). Enregistrée tout de suite, pour qu'elle parte vite.
    func setCaptureRequest(_ request: CaptureRequest?, for docID: UUID) {
        guard let i = index(docID), documents[i].captureRequest != request else { return }
        documents[i].captureRequest = request
        persist(i)
    }

    /// Étiquette du titre de la couverture (nil : celle du style).
    func setCoverLabel(_ label: String?, for docID: UUID) {
        guard let i = index(docID), documents[i].coverLabel != label else { return }
        documents[i].coverLabel = label
        persist(i)
    }

    func setCoverFont(_ font: String?, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].coverFont = font
        persist(i)
    }

    func setTables(_ tables: [PageTable], page slideID: UUID, in docID: UUID) {
        guard let i = index(docID),
              let j = scopedPagePositions([slideID], in: i)?.first ?? documents[i].slides.firstIndex(where: { $0.id == slideID }),
              (documents[i].slides[j].tables ?? []) != tables else { return }
        var next = documents[i].slides[j]
        next.tables = tables.isEmpty ? nil : tables
        setStoredSlide(next, at: j, in: i)
        persist(i, changedPages: [slideID])
    }

    /// Vide une page (encre, textes, images, photos, tableaux, texte clavier) en gardant son papier.
    func clearPage(_ slideID: UUID, in docID: UUID) {
        guard let i = index(docID), let j = documents[i].slides.firstIndex(where: { $0.id == slideID }) else { return }
        documents[i].slides[j].textBoxes = []
        documents[i].slides[j].images = []
        documents[i].slides[j].photos = []
        documents[i].slides[j].blocks = []
        documents[i].slides[j].tables = nil
        documents[i].slides[j].richText = nil
        persist(i)
    }

    func setRichText(_ data: Data, page slideID: UUID, in docID: UUID) {
        setRichTexts([slideID: data], in: docID)
    }

    /// Enregistrer toutes les pages touchées par une redistribution dans le même document.
    func setRichTexts(_ changes: [UUID: Data], margins: [UUID: CGFloat?] = [:], in docID: UUID) {
        guard !changes.isEmpty || !margins.isEmpty, let i = index(docID) else { return }
        let ids = Set(changes.keys).union(margins.keys)
        let indices = scopedPagePositions(ids, in: i) ?? Array(documents[i].slides.indices)
        var changed = Set<UUID>()
        for j in indices {
            let previous = documents[i].slides[j]
            let id = previous.id
            var next = previous
            if let data = changes[id] { next.richText = data }
            if let margin = margins[id] { next.keyboardMargin = margin }
            if next != previous {
                setStoredSlide(next, at: j, in: i)
                changed.insert(id)
            }
        }
        if !changed.isEmpty { persist(i, changedPages: changed) }
    }

    func deleteSlides(_ ids: [UUID], in docID: UUID) {
        guard let i = index(docID) else { return }
        for id in ids where documents[i].slides.contains(where: { $0.id == id }) { bases[docID]?.deleted.insert(id) }
        documents[i].slides.removeAll { ids.contains($0.id) }
        persist(i)
    }

    func moveSlides(fromOffsets source: IndexSet, toOffset destination: Int, in docID: UUID) {
        guard let i = index(docID) else { return }
        let slides = documents[i].slides
        guard !source.isEmpty, source.allSatisfy({ slides.indices.contains($0) }),
              (0...slides.count).contains(destination) else { return }
        let ordered = ReorderMath.moving(slides, sources: source, gap: destination)
        guard ordered.map(\.id) != slides.map(\.id) else { return }
        documents[i].slides = ordered
        persist(i)
    }

    /// Déplacement atomique d'un groupe, résolu par UUID sur la version actuelle.
    @discardableResult
    func moveSlides(_ ids: Set<UUID>, relativeTo target: UUID, after: Bool, in docID: UUID) -> Bool {
        guard let i = index(docID) else { return false }
        let slides = documents[i].slides
        let before = slides.map(\.id)
        let ordered = ReorderMath.movingIDs(before, selected: ids, target: target, after: after)
        guard ordered != before else { return false }
        let byID = Dictionary(uniqueKeysWithValues: slides.map { ($0.id, $0) })
        let result = ordered.compactMap { byID[$0] }
        guard result.count == slides.count else { return false }
        documents[i].slides = result
        persist(i)
        return true
    }

    func moveSlide(_ slideID: UUID, to targetID: UUID, in docID: UUID) {
        guard slideID != targetID, let i = index(docID),
              let from = documents[i].slides.firstIndex(where: { $0.id == slideID }),
              let to = documents[i].slides.firstIndex(where: { $0.id == targetID }) else { return }
        let slide = documents[i].slides.remove(at: from)
        documents[i].slides.insert(slide, at: to)
        persist(i)
    }

}
