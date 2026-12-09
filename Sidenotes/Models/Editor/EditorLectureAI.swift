import SwiftUI

extension NotebookEditorModel {
    var lectureAIEntries: [LectureAIEntry] {
        let selected = selection
        var entries: [LectureAIEntry] = []
        var seen = Set<UUID>()
        for (index, page) in pageIDs.enumerated() {
            var photos = photosOnPage(page) ?? []
            if let selected, selected.pageID == page { photos += selected.photos }
            for photo in LectureAIEntry.ordered(photos) where seen.insert(photo.id).inserted {
                entries.append(LectureAIEntry(pageID: page, pageNumber: index + 1,
                                             slideNumber: entries.count + 1, photo: photo))
            }
        }
        return entries
    }

    /// Navigation indépendante du mode objet : ni retrait du modèle, ni changement de cadre.
    func locateLectureAIPhoto(_ id: UUID) {
        guard let page = pageID(ofPhoto: id), let index = indexOfPage(page),
              let photo = photo(id) else { aiPanelPhotoID = nil; return }
        aiPanelPhotoID = id
        let rect = CGRect(origin: photo.origin, size: CGSize(width: photo.width, height: photo.imageHeight))
        layout.scroll(to: index, target: rect)
        updatePageTool()
    }

    func generateMissingLectureAI(_ id: UUID) {
        guard let photo = photo(id) else { return }
        let missing = SideNote.Kind.allCases.filter { kind in
            !photo.notes.contains { $0.kind == kind } && !(kind == .schema && photo.diagram != nil)
        }
        generateNotes(for: id, kinds: missing, includeTranscription: true)
    }

    var canCompileLectureAI: Bool { !inkReadBlocked && !store.newerFormat.contains(docID) }

    @discardableResult
    func compileLectureAI(_ categories: Set<LectureAINoteCategory>) -> Bool {
        guard canCompileLectureAI, !categories.isEmpty else { return false }
        let entries = lectureAIEntries
        guard entries.contains(where: { entry in categories.contains { $0.text(for: entry.photo) != nil } }) else {
            toast = "Aucun contenu IA disponible pour ces catégories"; return false
        }
        flushPendingRichEdit?()
        finalizeSelection()
        saveNow()
        guard !store.hasPendingWrites(for: docID) else {
            toast = "Sauvegarde en attente · réessaie après l'enregistrement"; return false
        }
        let landscape = document?.landscape == true
        let size = RichText.textSize(pageWidth: landscape ? PageMetrics.minHeight : PageMetrics.width,
                                     pageHeight: landscape ? PageMetrics.width : PageMetrics.minHeight)
        let sections = LectureAICompilation.sections(entries: lectureAIEntries, categories: categories)
        guard let pages = LectureAICompilation.paginate(sections, style: notebookTypingStyle, size: size),
              !pages.isEmpty else { toast = "Compilation impossible, aucune page ajoutée"; return false }
        let ids = store.appendCompiledAINotes(to: docID, pages: pages)
        guard let first = ids.first else { toast = "Impossible d'ajouter les pages"; return false }
        reload()
        aiPanelPhotoID = nil
        if let index = indexOfPage(first) { scrollTo(index) }
        toast = store.hasPendingWrites(for: docID)
            ? "Pages ajoutées en mémoire · sauvegarde à réessayer"
            : "\(ids.count) page(s) de notes éditables ajoutée(s)"
        return true
    }
}
