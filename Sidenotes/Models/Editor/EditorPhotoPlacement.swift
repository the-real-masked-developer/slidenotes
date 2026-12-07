import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Compagnon (le petit trombone)

    /// Nouvelle diapo : le compagnon la retient et, de temps en temps seulement, propose une action dans une bulle.
    func nudgeCompanion(for id: UUID) {
        companionPhoto = id
        guard CompanionSettings.enabled, CompanionSettings.bubbles, let p = photo(id),
              Date().timeIntervalSince(lastNudge) > CompanionSettings.bubbleCooldown else { return }
        let describe = ["Tu veux décrire cette diapo ? :)", "Je t'explique cette diapo ? :)", "Des notes sur celle-ci ? :)"]
        var message: String?
        if p.notes.isEmpty, !pendingNotes.contains(id), !(autoAINotes && ReviewModel.aiAvailable) {
            message = describe[nudgeCount % describe.count]
        } else if !p.showText, !p.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "J'ai lu le texte de la diapo. Je l'affiche ? :)"
        }
        guard let message else { return }
        lastNudge = .now
        nudgeCount += 1
        companionNudge = CompanionNudge(photo: id, message: message, token: nudgeCount)
    }

    /// Va à la diapo et la sélectionne (cadre, poignées, mini-barre).
    func revealPhoto(_ id: UUID) {
        finalizeSelection()
        guard let page = pagePhotos.first(where: { $0.value.contains { $0.id == id } })?.key,
              let photo = pagePhotos[page]?.first(where: { $0.id == id }) else { return }
        if let i = indexOfPage(page) { scrollTo(i) }
        pagePhotos[page]?.removeAll { $0.id == id }
        startSelection(Selection(pageID: page, strokes: [], boxes: [], images: [], photos: [photo], bounds: .zero))
    }

    /// Image simple sélectionnée → diapo : son texte est lu (et les notes en marge écrites), à la même place.
    func convertSelectedImageToSlide() {
        guard let sel = selection, sel.images.count == 1, sel.photos.isEmpty, sel.strokes.isEmpty, sel.boxes.isEmpty else { return }
        let img = sel.images[0]
        let url = store.pageImageURL(docID, img.id)
        guard let ui = UIImage(contentsOfFile: url.path), let data = ui.jpegData(compressionQuality: 0.9) else { return }
        let id = UUID()
        let paths = store.paths
        try? data.write(to: paths.photoOriginal(docID, id), options: .atomic)
        try? data.write(to: paths.photoCropped(docID, id), options: .atomic)
        var photo = SlidePhoto(id: id, origin: CGPoint(x: img.frame.minX, y: img.frame.minY), width: img.width,
                               aspect: img.aspect, quad: .full, detectedQuad: .full, enhance: false)
        photo.text = ""
        photo.showText = showSlideText
        selection = nil
        try? FileManager.default.removeItem(at: url)
        pagePhotos[sel.pageID, default: []].append(photo)
        pendingOCR.insert(id)
        drawingRevision += 1
        commit()
        relayout()
        Task { await recognizeText(of: id, image: ui) }
    }

    /// « here » (défaut) : sur la page affichée ; « flow » : sous le contenu, sinon nouvelle page ; « perPage » : une par page.
    static var placement: String { UserDefaults.standard.string(forKey: layoutKey) ?? "here" }
    static var onePerPage: Bool { placement == "perPage" }

    /// Trouve où poser la photo selon le réglage (page affichée, sous le contenu, ou une par page).
    func place(_ photo: inout SlidePhoto, preferring page: UUID) -> UUID {
        let m = PageMetrics.margin
        photo.origin = CGPoint(x: m, y: m)
        if Self.onePerPage { return placeOnOwnPage(&photo) }
        if Self.placement == "here", let slide = slide(page), !slide.isCover {
            // Sur la page affichée, toujours : sous le contenu s'il reste de la place, sinon en haut (par-dessus,
            // à replacer). La photo s'adapte à la page.
            let pageH = slide.pageMinHeight, pageW = slide.pageWidth
            photo.width = min(photo.width, pageW - 2 * m)
            if photo.frame.height > pageH - 2 * m {
                photo.width = max(120, photo.width * (pageH - 2 * m) / photo.frame.height)
            }
            var bottom: CGFloat = 0
            bottom = max(bottom, (pagePhotos[page] ?? []).map(\.frame.maxY).max() ?? 0)
            bottom = max(bottom, (pageImages[page] ?? []).map(\.frame.maxY).max() ?? 0)
            bottom = max(bottom, (textBoxes[page] ?? []).map { Self.frame(of: $0, pageHeight: pageH).maxY }.max() ?? 0)
            if let ink = inks[page], !ink.strokes.isEmpty { bottom = max(bottom, ink.bounds.maxY) }
            let y = bottom > 0 ? bottom + 24 : m
            photo.origin.y = y + photo.frame.height <= pageH - m ? y : m
            return page
        }
        guard let slide = slide(page), !slide.isCover else { return newPageFor(&photo, after: page) }
        let legacyContent = slide.hasPhoto || !slide.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if legacyContent { return newPageFor(&photo, after: page) }
        var bottom: CGFloat = 0
        bottom = max(bottom, (pagePhotos[page] ?? []).map(\.frame.maxY).max() ?? 0)
        bottom = max(bottom, (pageImages[page] ?? []).map(\.frame.maxY).max() ?? 0)
        bottom = max(bottom, (textBoxes[page] ?? []).map { Self.frame(of: $0).maxY }.max() ?? 0)
        if let ink = inks[page], !ink.strokes.isEmpty { bottom = max(bottom, ink.bounds.maxY) }
        let y = bottom > 0 ? bottom + 24 : m
        if y + photo.frame.height <= PageMetrics.minHeight - m {
            photo.origin.y = y
            return page
        }
        return newPageFor(&photo, after: page)
    }

    /// Une diapo par page, toujours à la suite (fin du carnet), toujours au même endroit : en haut, pleine largeur.
    /// La dernière page est réutilisée si elle est encore vierge.
    /// La photo s'adapte à la page (et pas l'inverse) : pleine largeur pour une diapo en paysage, plus étroite pour
    /// une photo en hauteur, pour que l'image ne dépasse pas la moitié de la page.
    static func fittedPhotoWidth(aspect: CGFloat, pageHeight: CGFloat = PageMetrics.minHeight) -> CGFloat {
        let maxImageHeight = (pageHeight - 2 * PageMetrics.margin) * 0.5
        return min(SlidePhoto.baseWidth, max(maxImageHeight * max(aspect, 0.25), 120))
    }

    private func placeOnOwnPage(_ photo: inout SlidePhoto) -> UUID {
        photo.origin = CGPoint(x: PageMetrics.margin, y: PageMetrics.margin)
        photo.width = Self.fittedPhotoWidth(aspect: photo.aspect)
        guard let last = pageIDs.last else { return newPageFor(&photo, after: UUID()) }
        if isBlank(last) { return last }
        return newPageFor(&photo, after: last)
    }

    /// Page vierge : pas une couverture, ni diapo, ni texte, ni encre, ni élément posé.
    private func isBlank(_ id: UUID) -> Bool {
        guard let s = slide(id), !s.isCover, !s.hasPhoto,
              s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, s.blocks.isEmpty else { return false }
        return (pagePhotos[id] ?? []).isEmpty && (pageImages[id] ?? []).isEmpty && (textBoxes[id] ?? []).isEmpty
            && (inks[id]?.strokes.isEmpty ?? true)
    }

    private func newPageFor(_ photo: inout SlidePhoto, after page: UUID) -> UUID {
        saveNow()
        guard let id = store.addPage(to: docID, like: page, after: page) else { return page }
        reload()
        photo.origin = CGPoint(x: PageMetrics.margin, y: PageMetrics.margin)
        return id
    }

    /// Recalcule la hauteur des pages (une photo agrandie peut allonger sa page).
    func relayout() {
        heights = pageIDs.map(measure)
        let old = origins, oldSize = totalSize
        computeOrigins()
        guard old != origins || oldSize != totalSize else { return }
        layoutRevision += 1                      // l'encre est par page : rien à déplacer
    }

    /// Modifie une photo, qu'elle soit posée sur la page ou dans la sélection.
    func updatePhoto(_ id: UUID, _ change: (inout SlidePhoto) -> Void) {
        if var sel = selection, let i = sel.photos.firstIndex(where: { $0.id == id }) {
            change(&sel.photos[i])
            selection = sel
            selection?.bounds = selectionBounds(of: sel)
            renderPreview()
        } else {
            for (page, list) in pagePhotos {
                if let i = list.firstIndex(where: { $0.id == id }) { change(&pagePhotos[page]![i]) }
            }
        }
        invalidateThumbnails()
        scheduleSave()
    }

    func photo(_ id: UUID) -> SlidePhoto? {
        selection?.photos.first { $0.id == id } ?? pagePhotos.values.flatMap { $0 }.first { $0.id == id }
    }

    /// Notes en marge (complément, réexplication, schéma, correction) : une seule requête IA par photo.
    func generateNotes(for id: UUID, kinds: [SideNote.Kind] = SideNotes.enabledKinds) {
        guard !pendingNotes.contains(id), !kinds.isEmpty, let p = photo(id) else { return }
        guard ReviewModel.aiAvailable else { toast = "Configure l'assistant IA dans Réglages pour les notes en marge"; return }
        pendingNotes.insert(id)
        invalidateThumbnails()
        let image = UIImage(contentsOfFile: store.paths.photoCropped(docID, id).path)
        let prompt = SideNotes.prompt(slideText: p.text, kinds: kinds)
        Task {
            defer { pendingNotes.remove(id); invalidateThumbnails() }
            do {
                let r = try await AIText.complete(system: AIPrompts.sideNotesSystem, prompt: prompt, image: image,
                                                  job: .sideNotes(slideText: p.text))
                if let note = r.modelNote, GeminiRouter.mode == .auto { toast = "Notes en marge · \(note)" }
                let notes = SideNotes.parse(r.text, kinds: kinds)
                let diagram = kinds.contains(.schema) && SideNotes.diagramMode != .explain ? SideNotes.parseDiagram(r.text) : nil
                guard !notes.isEmpty || diagram != nil else { toast = "Notes IA illisibles : réessaie depuis ✨ sur la photo"; return }
                updatePhoto(id) { $0.notes = notes; $0.diagram = diagram; $0.showNotes = true }
                if aiInPanel {
                    // Mode volet : les notes restent dans le volet IA, la page reste libre pour écrire.
                    updatePhoto(id) { $0.showNotes = false }
                } else if !notes.isEmpty {
                    // Les notes vont dans une zone de texte sous la photo (déplaçable, élargissable, police ajustée à la page).
                    placeNotesBox(for: id)
                }
                commit()
                relayout()
            } catch {
                toast = "Notes IA : \(error.localizedDescription)"
            }
        }
    }

}
