import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Volet IA (par page)

    func chat(_ page: UUID) -> [AIChatMessage] { slide(page)?.aiChat ?? [] }

    /// Ce que l'IA sait de la page : texte des diapos (ou du PDF), notes déjà rédigées, textes posés.
    func aiContext(_ page: UUID) -> String {
        guard let s = slide(page) else { return "" }
        var parts: [String] = []
        for p in pagePhotos[page] ?? s.photos {
            let t = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(t) }
            for n in p.notes { parts.append("\(n.kind.title) : " + n.text.replacingOccurrences(of: "**", with: "")) }
        }
        let pdf = s.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isPDF, !pdf.isEmpty { parts.append(pdf) }
        for b in textBoxes[page] ?? s.textBoxes where b.ai != true { parts.append(b.plainText) }
        return parts.joined(separator: "\n\n")
    }

    /// Question à l'IA sur la page : la question et la réponse sont enregistrées dans le volet de la page.
    func askAI(_ question: String, page: UUID) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !chatBusy.contains(page) else { return }
        guard ReviewModel.aiAvailable else { toast = "Configure l'assistant IA dans Réglages"; return }
        saveNow()
        store.appendChat(AIChatMessage(role: .user, text: q), page: page, in: docID)
        _ = captureState.beginChat(page: page)
        let context = aiContext(page)
        let history = chat(page).suffix(9).dropLast().map { ($0.role == .user ? "Étudiant : " : "Assistant : ") + $0.text }
            .joined(separator: "\n")
        let image = (pagePhotos[page]?.first).flatMap { UIImage(contentsOfFile: store.paths.photoCropped(docID, $0.id).path) }
        let prompt = "Contenu de la diapo :\n\(context.isEmpty ? "(pas de texte reconnu)" : context)\n\n"
            + (history.isEmpty ? "" : "Conversation précédente :\n\(history)\n\n") + "Question : \(q)"
        Task {
            defer { captureState.finishChat(page: page) }
            do {
                let r = try await AIText.complete(system: Self.chatSystem, prompt: prompt, image: image,
                                                  job: .action(.question, slideText: context, question: q))
                store.appendChat(AIChatMessage(role: .ai, text: r.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                                 page: page, in: docID)
            } catch {
                store.appendChat(AIChatMessage(role: .ai, text: "⚠️ " + error.localizedDescription), page: page, in: docID)
            }
        }
    }

    /// Réponse de l'IA posée sur la page, dans une zone de texte (sélectionnée : on la place où on veut).
    func insertAIText(_ text: String, page: UUID) {
        guard let s = slide(page) else { return }
        finalizeSelection()
        var box = TextBox(text: text, center: .zero, width: min(360, s.pageWidth - 2 * PageMetrics.margin), fontSize: 11,
                          colorHex: "#2B2F3A")
        box.autoFit = true
        box.ai = true
        box.center = CGPoint(x: s.pageWidth / 2, y: s.pageMinHeight * 0.6)
        startSelection(Selection(pageID: page, strokes: [], boxes: [box], images: [], bounds: .zero))
        commit()
        toast = "Posé dans la page · glisse pour placer"
    }

    func clearChat(_ page: UUID) {
        saveNow()
        store.clearChat(page: page, in: docID)
    }

    /// Tout le volet d'une page en texte (copier, exporter).
    func panelText(_ page: UUID) -> String {
        var out: [String] = []
        let n = (indexOfPage(page) ?? 0) + 1
        out.append("Page \(n)")
        for p in pagePhotos[page] ?? [] where !p.notes.isEmpty {
            out.append(Self.notesText(p.notes).replacingOccurrences(of: "**", with: ""))
        }
        for m in chat(page) {
            out.append((m.role == .user ? "❓ " : "💬 ") + m.text.replacingOccurrences(of: "**", with: ""))
        }
        return out.joined(separator: "\n\n")
    }

    /// Lecture du texte d'une diapo en arrière-plan, puis notes en marge automatiques.
    func recognizeText(of id: UUID, image: UIImage) async {
        guard let cg = image.cgImage else { pendingOCR.remove(id); return }
        let text = await TextRecognizer.recognize(cg)
        pendingOCR.remove(id)
        guard photo(id) != nil else { return }
        // Le texte complet reste toujours enregistré (`ocrText` : recherche, IA, flashcards) ; le texte affiché peut
        // laisser de côté les étiquettes des schémas si on l'a choisi.
        let keep = keepSchemaText
        let shown = keep ? text : text.components(separatedBy: TextRecognizer.diagramMarker)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        updatePhoto(id) { $0.text = shown; $0.ocrText = text }
        relayout()
        // Notes en marge automatiques (pas en mode Raccourcis : il ferait sortir de l'app à chaque photo).
        if autoAINotes, AIProvider.current != .shortcut, ReviewModel.aiAvailable {
            generateNotes(for: id)
        }
        nudgeCompanion(for: id)
    }

}
