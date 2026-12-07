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
        let current = document?.captureRequest
        if let w = waitingCapture, current?.id != w.id {
            waitingCapture = nil
            receivedCaptureToken += 1
            toast = "Photo reçue ✓"
            if let page = w.page, let i = indexOfPage(page) { scrollTo(i) }
        }
        if let r = current, CaptureRequestRules.shouldAnswer(requestDevice: r.device, myDevice: SyncIO.deviceID, requestDate: r.date,
                                                               now: .now, alreadyHandled: handledRequests.contains(r.id)) {
            if pendingCaptureRequest?.id != r.id { pendingCaptureRequest = r }
        } else if pendingCaptureRequest != nil {
            pendingCaptureRequest = nil
        }
    }

    /// iPhone / iPad : « Plus tard » (le bandeau disparaît ; la demande reste pour un autre appareil).
    func declineCaptureRequest() {
        if let r = pendingCaptureRequest { handledRequests.insert(r.id) }
        pendingCaptureRequest = nil
    }

    /// iPhone / iPad : la photo demandée va sur la page affichée par l'appareil qui l'a demandée, puis la demande est close
    /// et tout est enregistré aussitôt (la photo part vers le Mac sans attendre).
    func answerCaptureRequest(_ r: CaptureRequest, data: Data, chosen: Quad?) {
        handledRequests.insert(r.id)
        pendingCaptureRequest = nil
        insertCapturedPhoto(data, chosen: chosen, onPage: r.page) { [weak self] in
            guard let self else { return }
            if self.document?.captureRequest?.id == r.id { self.store.setCaptureRequest(nil, for: self.docID) }
            self.saveNow()
            self.toast = "Photo envoyée au \(r.from)"
        }
    }

    func insertCapturedPhoto(_ data: Data, chosen: Quad? = nil, onPage target: UUID? = nil, afterPlaced: (() -> Void)? = nil) {
        guard let current = target.flatMap({ pageIDs.contains($0) ? $0 : nil }) ?? currentPageID else { return }
        finalizeSelection()
        let enhance = SettingsKeys.enhanceByDefault
        // Mode cours à cadres : la photo va dans le cadre suivant (sauf photo demandée sur une page ordinaire).
        if lectureTemplate != nil, target == nil || slide(current)?.lecture != nil,
           let reserved = reserveLectureSlot(preferring: target == nil ? nil : current) {
            Task {
                let result = await Task.detached(priority: .userInitiated) { () -> (Quad, UIImage)? in
                    guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
                    let quad = chosen ?? QuadDetector.detect(in: cg) ?? .full
                    guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
                    return (quad, crop)
                }.value
                guard let r = result else { releaseSlot(reserved.slot, on: reserved.page); toast = "Photo illisible"; return }
                await placeInSlot(reserved, data: data, cropped: r.1, quad: r.0, enhance: enhance, afterPlaced: afterPlaced)
            }
            return
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (CGImage, Quad, UIImage)? in
                guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
                let quad = chosen ?? QuadDetector.detect(in: cg) ?? .full
                guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
                return (cg, quad, crop)
            }.value
            guard let r = result else { toast = "Photo illisible"; return }
            let quad = r.1, cropped = r.2

            let id = UUID()
            let paths = store.paths
            try? FileManager.default.createDirectory(at: paths.folder(docID), withIntermediateDirectories: true)
            try? data.write(to: paths.photoOriginal(docID, id), options: .atomic)
            try? cropped.jpegData(compressionQuality: 0.88)?.write(to: paths.photoCropped(docID, id), options: .atomic)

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
