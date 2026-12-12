import SwiftUI
import Foundation

enum CourseMediaRevisionResult: Equatable { case applied, separate, retry }

extension NotebookEditorModel {
    /// Publication non destructive : deux fichiers sous un UUID neuf, puis
    /// référence du média dans la diapo logique. Le cadre et ses notes restent
    /// inchangés. Aucun fichier précédent n'est écrasé ou supprimé.
    func applyCourseMediaRevision(data: Data, packetID: UUID, revision: CourseCaptureRevision,
                                  chosen: Quad?, warning: String?, autoCrop: Bool,
                                  remote: Bool) async -> CourseMediaRevisionResult {
        guard CourseCaptureCompatibility.canGenerateMediaRevisions,
              revision.combineVisibleRegions != true || CourseCaptureCompatibility.canGenerateComposites else { return .retry }
        guard revision.valid(packetID: packetID), !data.isEmpty,
              data.count <= DirectCapturePhoto.maximumBytes,
              !inkReadBlocked, !store.newerFormat.contains(docID) else { return .retry }
        // Une retransmission d'un paquet déjà conservé en vue complémentaire
        // ne doit pas tenter une deuxième amélioration.
        if photo(packetID) != nil { return .separate }
        guard let previous = photo(revision.logicalID) else { return .separate }
        if previous.retainedMediaIDs.contains(packetID) {
            let url = store.paths.photoOriginal(docID, packetID)
            let expected = ShareCrypto.sha256(data)
            guard let actual = try? await StorageIOWorker.perform({ ShareCrypto.sha256(try Data(contentsOf: url)) }),
                  ShareCrypto.same(expected, actual) else { return .retry }
            return await confirmCourseRevision(logical: revision.logicalID, media: packetID) ? .applied : .retry
        }
        guard previous.mediaID == revision.baseMediaID, previous.captureWarning != nil, previous.captureComposite != true,
              previous.slot != nil, previous.quad == previous.detectedQuad, previous.quad != .full,
              autoCrop, let chosen, chosen != .full, CropHandleGeometry.valid(chosen.points) else { return .separate }
        if remote {
            guard await waitForDirectCaptureIdle() else { return .retry }
        } else {
            guard courseRevisionIdle else { return .retry }
        }
        let url = store.paths.photoOriginal(docID, previous.mediaID)
        let result = await Task.detached(priority: .userInitiated) { () -> (UIImage, String?)? in
            guard let oldData = try? Data(contentsOf: url),
                  let old = CoursePhotoEvaluator.assess(oldData, fixedQuad: previous.quad),
                  let next = CoursePhotoEvaluator.assess(data, fixedQuad: chosen), next.same(as: old),
                  let oldMask = old.mask, let newMask = next.mask else { return nil }
            if revision.combineVisibleRegions == true {
                guard let image = CoursePhotoFusion.compose(baseData: oldData, base: old, donorData: data, donor: next) else { return nil }
                let aspect = image.size.width / max(image.size.height, 1)
                guard previous.aspect > 0, abs(aspect/previous.aspect-1) <= 0.005 else { return nil }
                return (image, "Image composite : pixels de deux clichés réels, originaux conservés. Vérifie la diapo.")
            }
            guard CoursePhotoIdentity.retainsCoverage(old: oldMask, new: newMask),
                  next.metrics.improves(old.metrics),
                  let cg = ImageProcessor.uprightImage(from: data),
                  let image = ImageProcessor.crop(cg, quad: chosen, enhance: previous.enhance) else { return nil }
            let aspect = image.size.width / max(image.size.height, 1)
            // Garder les annotations alignées avec les caractères : ne pas
            // remplacer une photo dont l'emprise/aspect diffère sensiblement.
            guard previous.aspect > 0, abs(aspect / previous.aspect - 1) <= 0.015 else { return nil }
            return (image, next.metrics.warning)
        }.value
        guard let (image, qualityWarning) = result else { return .separate }
        let currentID = revision.logicalID
        guard courseRevisionIdle, let current = photo(currentID),
              current.mediaID == previous.mediaID, current.version == previous.version,
              current.quad == previous.quad, current.captureWarning != nil,
              current.slot != nil else { return .retry }
        do {
            try await writeNewPhotoOffMain(data, cropped: image.jpegData(compressionQuality: 0.9), id: packetID)
        } catch { toast = "Meilleur cliché conservé en attente : écriture impossible."; return .retry }
        if remote {
            guard await waitForDirectCaptureIdle() else { return .retry }
        }
        guard courseRevisionIdle, let latest = photo(currentID),
              latest.mediaID == previous.mediaID, latest.version == previous.version,
              latest.quad == previous.quad, latest.captureWarning != nil, latest.slot != nil else { return .retry }
        // L'OCR ancien reste disponible tant que le nouveau texte n'a pas été
        // confirmé. Aucun remplacement du texte saisi ni des notes IA.
        updatePhoto(currentID) { p in
            p.captureMediaHistory = p.retainedMediaIDs.filter { $0 != p.id }
            p.captureMediaID = packetID
            p.quad = chosen; p.detectedQuad = chosen
            p.aspect = image.size.width / max(image.size.height, 1)
            p.captureWarning = qualityWarning ?? warning
            p.captureComposite = revision.combineVisibleRegions == true ? true : nil
            p.version += 1
        }
        commit()
        relayout()
        guard await confirmCourseRevision(logical: currentID, media: packetID) else { return .retry }
        toast = revision.combineVisibleRegions == true ? "Vue composite · originaux conservés" : "Diapo améliorée · notes conservées"
        // OCR de la révision, sans déclencher de nouveau les notes automatiques.
        if let cg = image.cgImage {
            Task { [weak self] in
                let text = await TextRecognizer.recognize(cg)
                guard let self, !text.isEmpty, let photo = self.photo(currentID),
                      photo.mediaID == packetID else { return }
                self.updatePhoto(currentID) { p in
                    let oldOCR = p.ocrText
                    let oldWords = Set(oldOCR.split(whereSeparator: \.isWhitespace).map(String.init))
                    let newWords = Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
                    if oldWords.isSubset(of: newWords) {
                        if p.text == oldOCR || (p.text.isEmpty && oldOCR.isEmpty) { p.text = text }
                        p.ocrText = text
                    }
                }
                self.commit(); self.relayout(); self.scheduleSave()
            }
        }
        return .applied
    }

    private var courseRevisionIdle: Bool {
        !inkReadBlocked && !store.newerFormat.contains(docID) && inkGestureActive?() != true &&
            !objectDragging && selection == nil && activeTextView?.isFirstResponder != true
    }

    private func confirmCourseRevision(logical: UUID, media: UUID) async -> Bool {
        guard await saveNowOffMain(), !store.hasPendingWrites(for: docID) else { return false }
        return document?.slides.contains { page in
            page.photos.contains { $0.id == logical && $0.retainedMediaIDs.contains(media) }
        } == true
    }
}
