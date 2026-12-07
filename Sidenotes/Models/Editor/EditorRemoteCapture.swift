import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Photos de diapo

    /// Photo prise depuis le carnet : rognage auto + texte, posée sur la page affichée (ou la suivante si pleine).
    // MARK: Photo demandée par un autre appareil (le Mac demande, l'iPhone ou l'iPad prend la photo)

    /// Nom de cet appareil dans les demandes (« Mac », « iPad », « iPhone »).
    static var deviceLabel: String {
        #if targetEnvironment(macCatalyst)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad"
        #endif
    }

    /// Mac : demande une photo à l'iPhone / l'iPad qui a ce carnet ouvert ; elle arrivera sur la page affichée.
    func requestRemoteCapture() {
        saveNow()
        let r = CaptureRequest(id: UUID(), page: currentPageID, from: Self.deviceLabel, device: SyncIO.deviceID, date: .now)
        store.setCaptureRequest(r, for: docID)
        waitingCapture = r
    }

    /// Mac : demande annulée (fenêtre fermée sans photo).
    func cancelRemoteCapture() {
        guard let r = waitingCapture else { return }
        waitingCapture = nil
        if document?.captureRequest?.id == r.id { store.setCaptureRequest(nil, for: docID) }
    }

    /// Après une synchro : demande à proposer (iPhone / iPad), ou photo reçue (Mac).
    func checkCaptureRequest() {
        if let received = captureState.receive(current: document?.captureRequest, device: SyncIO.deviceID, now: .now) {
            toast = "Photo reçue ✓"
            if let page = received.page, let i = indexOfPage(page) { scrollTo(i) }
        }
    }

    /// iPhone / iPad : « Plus tard » (le bandeau disparaît ; la demande reste pour un autre appareil).
    func declineCaptureRequest() {
        captureState.declinePending()
    }

    /// iPhone / iPad : la photo demandée va sur la page affichée par l'appareil qui l'a demandée, puis la demande est close
    /// et tout est enregistré aussitôt (la photo part vers le Mac sans attendre).
    func answerCaptureRequest(_ r: CaptureRequest, data: Data, chosen: Quad?) {
        captureState.markHandled(r.id)
        insertCapturedPhoto(data, chosen: chosen, onPage: r.page) { [weak self] in
            guard let self else { return }
            if self.document?.captureRequest?.id == r.id { self.store.setCaptureRequest(nil, for: self.docID) }
            self.saveNow()
            self.toast = "Photo envoyée au \(r.from)"
        }
    }

    /// Écrit les fichiers d'une nouvelle photo avant toute référence au modèle.
    func writeNewPhoto(_ original: Data, cropped: Data?, id: UUID) throws {
        guard !inkReadBlocked, !store.newerFormat.contains(docID),
              document != nil else { throw CocoaError(.fileWriteNoPermission) }
        let paths = store.paths
        try SyncIO.writePhotoPair(original: original, cropped: cropped,
                                  originalURL: paths.photoOriginal(docID, id),
                                  croppedURL: paths.photoCropped(docID, id))
    }

    /// Variante pour les captures déjà asynchrones. Le placement ne traverse
    /// jamais la suspension ; il est revalidé après confirmation des deux fichiers.
    func writeNewPhotoOffMain(_ original: Data, cropped: Data?, id: UUID) async throws {
        guard !inkReadBlocked, !store.newerFormat.contains(docID),
              let doc = document, doc.deletedAt == nil else { throw CocoaError(.fileWriteNoPermission) }
        let paths = store.paths
        let originalURL = paths.photoOriginal(docID, id)
        let croppedURL = paths.photoCropped(docID, id)
        try await StorageIOWorker.perform {
            try SyncIO.writePhotoPair(original: original, cropped: cropped,
                                      originalURL: originalURL, croppedURL: croppedURL)
        }
        guard store.paths.root == paths.root, !inkReadBlocked, !store.newerFormat.contains(docID),
              let current = document, current.id == doc.id, current.deletedAt == nil
        else { throw CocoaError(.fileWriteNoPermission) }
    }

    func insertCapturedPhoto(_ data: Data, chosen: Quad? = nil, onPage target: UUID? = nil, afterPlaced: (() -> Void)? = nil) {
        guard !inkReadBlocked, !store.newerFormat.contains(docID),
              let current = target.flatMap({ pageIDs.contains($0) ? $0 : nil }) ?? currentPageID else { return }
        finalizeSelection()
        let enhance = SettingsKeys.enhanceByDefault
        // Mode cours à cadres : la photo va dans le cadre suivant (sauf photo demandée sur une page ordinaire).
        if lectureTemplate != nil, target == nil || slide(current)?.lecture != nil,
           let reserved = reserveLectureSlot(preferring: target == nil ? nil : current) {
            Task {
                let result = await EditorCaptureController.prepare(data: data, chosen: chosen, enhance: enhance)
                guard let r = result else { releaseSlot(reserved.slot, on: reserved.page); toast = "Photo illisible"; return }
                await placeInSlot(reserved, data: data, cropped: r.1, quad: r.0, enhance: enhance, afterPlaced: afterPlaced)
            }
            return
        }
        Task {
            let result = await EditorCaptureController.prepare(data: data, chosen: chosen, enhance: enhance)
            guard let r = result else { toast = "Photo illisible"; return }
            let quad = r.0, cropped = r.1

            guard slide(current) != nil else { toast = "Page indisponible : photo non ajoutée."; return }
            let id = UUID()
            do {
                try await writeNewPhotoOffMain(data, cropped: cropped.jpegData(compressionQuality: 0.88), id: id)
                guard slide(current) != nil else { throw CocoaError(.fileWriteNoSuchFile) }
            }
            catch {
                toast = "Photo non ajoutée : écriture impossible. Réessaie."
                return
            }

            let aspect = max(cropped.size.width / max(cropped.size.height, 1), 0.25)
            var photo = SlidePhoto(id: id, origin: .zero, width: Self.fittedPhotoWidth(aspect: aspect),
                                   aspect: aspect, quad: quad, detectedQuad: quad, enhance: enhance)
            photo.text = " "                                    // réserve une ligne en attendant la lecture
            let page = place(&photo, preferring: current)
            photo.text = ""
            photo.showText = showSlideText                      // texte lu affiché ou non (réglage)
            pagePhotos[page, default: []].append(photo)
            pendingOCR.insert(id)
            commit()
            if let i = indexOfPage(page) { relayout(); scrollTo(i) }
            // Sur page clavier, le UITextView ne doit pas rendre la photo inaccessible.
            if slide(page)?.isKeyboard == true {
                flushPendingRichEdit?()
                activeTextView?.resignFirstResponder()
                selectElement(at: CGPoint(x: photo.frame.midX, y: photo.origin.y + photo.imageHeight / 2), on: page)
            }
            afterPlaced?()                                          // photo demandée par le Mac : envoyée tout de suite
            await recognizeText(of: id, image: cropped)
        }
    }

}
