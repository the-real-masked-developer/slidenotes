import SwiftUI
import PencilKit
import Observation

struct EditorCompanionNudge: Equatable { var photo: UUID; var message: String; var token: Int }

/// Propriétaire de l'état des traitements photo/OCR/IA. Les opérations de
/// placement et de persistance sont des commandes explicites du coordinateur.
@MainActor @Observable
final class EditorCaptureController {
    var pendingOCR: Set<UUID> = []
    var pendingNotes: Set<UUID> = []
    var pendingCaptureRequest: CaptureRequest?
    var waitingCapture: CaptureRequest?
    var receivedCaptureToken = 0
    @ObservationIgnored var handledRequests: Set<UUID> = []
    var newSlideBanner: Int?
    @ObservationIgnored private(set) var reservedSlots: [UUID: Set<Int>] = [:]
    var chatBusy: Set<UUID> = []
    var companionNudge: EditorCompanionNudge?
    var companionPhoto: UUID?
    @ObservationIgnored var lastNudge: Date = .distantPast
    @ObservationIgnored var nudgeCount = 0

    func reserve(page: UUID, slot: Int) { reservedSlots[page, default: []].insert(slot) }

    func release(page: UUID, slot: Int) {
        reservedSlots[page]?.remove(slot)
        if reservedSlots[page]?.isEmpty == true { reservedSlots[page] = nil }
    }

    /// Décodage, détection et rognage hors thread principal ; un seul pipeline
    /// partagé par les captures libres, le cours et les demandes distantes.
    static func prepare(data: Data, chosen: Quad? = nil, autoCrop: Bool = true,
                        enhance: Bool) async -> (Quad, UIImage)? {
        await Task.detached(priority: .userInitiated) { () -> (Quad, UIImage)? in
            guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
            let quad = chosen ?? (autoCrop ? (QuadDetector.detect(in: cg) ?? .full) : .full)
            guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
            return (quad, crop)
        }.value
    }

    /// Une demande IA en cours n'est pas réémise pour la même page.
    func beginChat(page: UUID) -> Bool { chatBusy.insert(page).inserted }
    func finishChat(page: UUID) { chatBusy.remove(page) }
}
