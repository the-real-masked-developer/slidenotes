import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Carnets

    /// Nouveau carnet : avec ou sans page de couverture, papier par défaut choisi.
    @discardableResult
    func createDocument(title: String? = nil, cover: Bool = false, coverHex: String = Swatches.covers[0],
                        paper: PaperStyle = .defaultStyle, tone: PaperTone = .defaultTone,
                        folderID: UUID? = nil, coverFont: String? = nil, landscape: Bool = false,
                        horizontal: Bool = false, coverStyle: String? = nil, coverLabel: String? = nil,
                        lectureTemplate: LectureTemplate? = nil, lectureAppearance: LectureNoteAppearance? = nil,
                        lectureAI: Bool? = nil) -> ScanDocument {
        let t = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var doc = ScanDocument(id: UUID(),
                               title: t.isEmpty ? "Cours du " + Date.now.formatted(.dateTime.day().month(.wide).year()) : t,
                               createdAt: .now, updatedAt: .now, slides: [], coverHex: coverHex, folderID: folderID,
                               defaultPaper: paper.rawValue, defaultTone: tone.rawValue)
        doc.coverFont = coverFont
        if cover {
            doc.coverStyle = coverStyle
            doc.coverLabel = coverLabel
        }
        doc.lectureTemplate = lectureTemplate
        if lectureTemplate != nil {
            doc.lectureNoteAppearance = lectureAppearance ?? LectureTemplate.legacyNoteAppearance
            if let lectureAI { doc.aiNotes = lectureAI; doc.aiInPanel = lectureAI }
        }
        doc.pressureCurve = PressureCurve.storedDefault.values
        if landscape { doc.landscape = true }
        if horizontal { doc.horizontal = true }
        if cover {
            doc.slides.append(Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                                    text: "", ocrText: "", createdAt: .now, version: 0, isCover: true))
        }
        // Page « Écriture clavier » marquée comme telle (sinon la zone d'écriture au clavier ne s'ouvrait pas).
        var firstPage = Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                              text: "", ocrText: "", createdAt: .now, version: 0,
                              paper: paper.rawValue,
                              landscape: landscape ? true : nil)
        if let lectureTemplate {
            firstPage.lecture = lectureTemplate
            firstPage.landscape = lectureTemplate.landscape ? true : nil
            if firstPage.paper == PaperStyle.keyboard.rawValue { firstPage.paper = PaperStyle.lined.rawValue }
        }
        doc.slides.append(firstPage)
        // Les réglages de création sont complets avant la première écriture coordonnée.
        documents.append(doc)
        persist(documents.count - 1)
        return documents.first(where: { $0.id == doc.id }) ?? doc
    }

    /// Réessaie le même carnet, sans créer un autre UUID ni supprimer les données en attente.
    func retryNotebookCreation(_ id: UUID) -> Bool {
        guard let i = index(id), !newerFormat.contains(id) else { return false }
        if hasPendingWrites(for: id) { persist(i) }
        return !hasPendingWrites(for: id)
    }

    /// Carnets « Écriture clavier » créés avant le correctif : leurs pages vierges sans papier propre
    /// (affichées comme pages clavier) deviennent de vraies pages clavier. Rien n'est effacé.
    func repairKeyboardPages(_ docID: UUID) {
        guard let i = index(docID), documents[i].defaultPaper == PaperStyle.keyboard.rawValue else { return }
        var changed = false
        for k in documents[i].slides.indices {
            let s = documents[i].slides[k]
            guard s.paper == nil, !s.isCover, !s.isPDF, !s.hasPhoto, s.photos.isEmpty, s.images.isEmpty,
                  s.textBoxes.isEmpty, s.blocks.isEmpty, (s.tables ?? []).isEmpty else { continue }
            documents[i].slides[k].paper = PaperStyle.keyboard.rawValue
            changed = true
        }
        if changed { persist(i) }
    }

    func rename(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = index(id), !t.isEmpty else { return }
        documents[i].title = t
        persist(i)
    }

    func setCover(_ hex: String, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].coverHex = hex
        persist(i)
    }

    func setDefaultPaper(_ paper: PaperStyle, tone: PaperTone, for docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].defaultPaper = paper.rawValue
        documents[i].defaultTone = tone.rawValue
        persist(i)
    }

    func hasCoverPage(_ docID: UUID) -> Bool { document(docID)?.slides.first?.isCover ?? false }

    func setCoverPage(_ on: Bool, for docID: UUID) {
        guard let i = index(docID) else { return }
        if on, !(documents[i].slides.first?.isCover ?? false) {
            documents[i].slides.insert(Slide(id: UUID(), hasPhoto: false, quad: .full, detectedQuad: .full, enhance: false,
                                             text: "", ocrText: "", createdAt: .now, version: 0, isCover: true), at: 0)
        } else if !on {
            documents[i].slides.removeAll { $0.isCover }
        }
        persist(i)
    }

}
