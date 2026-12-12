import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Mode cours

    /// Mise en page des fiches diapo de ce carnet.
    var lectureLayout: LectureLayout {
        get { LectureLayout(rawValue: document?.lectureLayout ?? "") ?? .stack }
        set { store.setLectureLayout(newValue.rawValue, for: docID) }
    }

    /// Notes de l'IA dans le volet à côté de la page (et non sur la page).
    var aiInPanel: Bool {
        get { hasLectureMode || (document?.aiInPanel ?? false) }
        set { store.setAIInPanel(newValue, for: docID) }
    }

    /// Mode cours : chaque diapo capturée devient une **fiche** à la fin du carnet : la photo, son texte lu
    /// (modifiable) et de la place pour les notes, au stylet ou au clavier.
    /// `autoCrop` : la diapo est détectée et rognée ; sinon la photo est gardée entière.
    func addLectureSlide(_ data: Data, autoCrop: Bool = true, captureID: UUID? = nil,
                         chosen: Quad? = nil, warning: String? = nil, onInserted: ((UUID?) -> Void)? = nil) {
        guard !inkReadBlocked, !store.newerFormat.contains(docID) else { onInserted?(nil); return }
        if let captureID, photo(captureID) != nil {
            let url = store.paths.photoOriginal(docID, captureID)
            guard let original = try? Data(contentsOf: url), ShareCrypto.same(ShareCrypto.sha256(original), ShareCrypto.sha256(data)) else {
                toast = "Photo de secours : identité incohérente, original conservé."
                onInserted?(nil); return
            }
            onInserted?(captureID); return
        }
        if let reserved = reserveLectureSlot() {
            let enhance = SettingsKeys.enhanceByDefault
            Task {
                let result = await EditorCaptureController.prepare(data: data, chosen: autoCrop ? chosen : .full, autoCrop: autoCrop, enhance: enhance, thorough: true)
                guard let r = result else { releaseSlot(reserved.slot, on: reserved.page); toast = "Photo illisible"; onInserted?(nil); return }
                await placeInSlot(reserved, data: data, cropped: r.1, quad: r.0, enhance: enhance, onInserted: onInserted,
                                  captureID: captureID, captureWarning: warning)
            }
            return
        }
        saveNow()
        let layout = lectureLayout
        guard let page = store.addBlankPage(to: docID, after: pageIDs.last, paper: .lined) else { onInserted?(nil); return }
        if layout == .side { store.setLandscape(true, pages: [page], in: docID) }
        reload()
        if let i = indexOfPage(page) { scrollTo(i) }
        let enhance = SettingsKeys.enhanceByDefault
        Task {
            let result = await EditorCaptureController.prepare(data: data, chosen: autoCrop ? chosen : .full, autoCrop: autoCrop, enhance: enhance, thorough: true)
            guard let r = result, slide(page) != nil else { toast = "Photo illisible"; onInserted?(nil); return }
            let quad = r.0, cropped = r.1
            let id = captureID ?? UUID()
            do { try await writeNewPhotoOffMain(data, cropped: cropped.jpegData(compressionQuality: 0.88), id: id) }
            catch {
                toast = "Photo non ajoutée : écriture impossible. Réessaie."
                onInserted?(nil)
                return
            }
            guard let slide = slide(page) else { toast = "Page indisponible : photo non ajoutée."; onInserted?(nil); return }
            let aspect = max(cropped.size.width / max(cropped.size.height, 1), 0.25)
            let m = PageMetrics.margin, pw = slide.pageWidth, ph = slide.pageMinHeight
            let width: CGFloat
            if layout == .side {
                // Colonne de gauche, la photo tient en hauteur dans la page.
                width = min((pw - 3 * m) / 2, (ph - 2 * m) * aspect)
            } else {
                width = min(Self.fittedPhotoWidth(aspect: aspect, pageHeight: ph), pw - 2 * m)
            }
            var photo = SlidePhoto(id: id, origin: CGPoint(x: m, y: m), width: width, aspect: aspect,
                                   quad: quad, detectedQuad: quad, enhance: enhance)
            // Texte lu : affiché seulement si on l'a demandé (sous la photo, ou à droite en mise en page « side »).
            photo.showText = layout == .side ? false : showSlideText
            photo.captureWarning = warning
            if let warning { toast = warning }
            pagePhotos[page, default: []].append(photo)
            pendingOCR.insert(id)
            commit()
            relayout()
            saveNow()                                         // enregistrée tout de suite : l'iPad la reçoit au plus vite
            onInserted?(id)
            await recognizeText(of: id, image: cropped)
            if layout == .side && showSlideText { placeSlideTextBox(for: id, on: page) }
            saveNow()                                         // puis son texte
        }
    }

    /// Même récepteur logique pour les photos locales et distantes.
    func acceptLocalCourseDraft(_ draft: CourseCaptureDraft, onInserted: @escaping (UUID?) -> Void) {
        guard let revision = draft.revision else {
            addLectureSlide(draft.data, autoCrop: draft.autoCrop, captureID: draft.id,
                            chosen: draft.chosen, warning: draft.warning, onInserted: onInserted)
            return
        }
        Task {
            switch await applyCourseMediaRevision(data: draft.data, packetID: draft.id, revision: revision,
                                                  chosen: draft.chosen, warning: draft.warning,
                                                  autoCrop: draft.autoCrop, remote: false) {
            case .applied: onInserted(revision.logicalID)
            case .retry: onInserted(nil)
            case .separate:
                addLectureSlide(draft.data, autoCrop: draft.autoCrop, captureID: draft.id,
                                chosen: draft.chosen, warning: "Vue complémentaire : révision non appliquée au cadre initial.",
                                onInserted: onInserted)
            }
        }
    }

    /// Fiche « photo à gauche » : le texte lu va dans une zone de texte modifiable, colonne de droite.
    private func placeSlideTextBox(for id: UUID, on page: UUID) {
        guard let p = photo(id), let slide = slide(page) else { return }
        let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let m = PageMetrics.margin
        let x0 = p.origin.x + p.width + m
        let w = max(slide.pageWidth - x0 - m, 120)
        var box = TextBox(text: text, center: .zero, width: w - 12, fontSize: 12, colorHex: "#1C1C1E")
        box.autoFit = true
        box.sourcePhoto = id
        box.center = CGPoint(x: x0 + w / 2, y: m + box.height(fontSize: box.fontSize) / 2)
        textBoxes[page, default: []].append(box)
        fitIntoPage(page, only: [box.id])
        commit()
        relayout()
    }

}
