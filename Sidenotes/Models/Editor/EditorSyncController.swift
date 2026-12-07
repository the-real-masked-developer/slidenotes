import SwiftUI
import PencilKit
import Observation

/// Politique de présence et d'intégration distante. Le coordinateur fournit
/// les opérations de stockage, sans référence inverse ni minuterie additionnelle.
@MainActor @Observable
final class EditorSyncController {
    private(set) var othersEditing: [String] = []
    @ObservationIgnored private var lastPresence: Date = .distantPast

    /// Le rythme historique est conservé ; la vue n'implémente plus la politique.
    func interval(waitingForCapture: Bool, lowPower: Bool) -> TimeInterval {
        waitingForCapture ? 2 : (lowPower ? 30 : (othersEditing.isEmpty ? 15 : 4))
    }

    func poll(now: Date, busy: Bool, announce: () -> Void,
              peers: () -> [String], hasChanges: () -> Bool) -> Bool {
        if now.timeIntervalSince(lastPresence) > 45 {
            announce()
            lastPresence = now
        }
        let others = peers()
        if others != othersEditing { othersEditing = others }
        guard !busy else { return false }
        return hasChanges()
    }
    func run(waitingForCapture: () -> Bool, lowPower: () -> Bool,
             isActive: () -> Bool, poll: () async -> Void) async {
        while !Task.isCancelled {
            let wait = interval(waitingForCapture: waitingForCapture(), lowPower: lowPower())
            do { try await Task.sleep(for: .seconds(wait)) }
            catch { return }
            guard !Task.isCancelled else { return }
            if isActive() { await poll() }
        }
    }

}
