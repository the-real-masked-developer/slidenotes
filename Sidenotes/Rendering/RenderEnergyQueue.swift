import Foundation

/// Politique déterministe et sans horloge. Les opérations interactives
/// passent devant la composition secondaire ; FIFO à priorité égale.
struct RenderEnergyQueue: Sendable {
    enum Priority: Int, Sendable { case maintenance, interactive }
    struct Ticket: Equatable, Sendable {
        let id: UUID
        let priority: Priority
    }
    private(set) var current: Ticket?
    private(set) var waiting: [Ticket] = []
    private(set) var maintenanceAllowed = true

    mutating func enqueue(_ ticket: Ticket) -> Ticket? {
        guard current?.id != ticket.id, !waiting.contains(where: { $0.id == ticket.id }) else { return nil }
        waiting.append(ticket)
        return startNext()
    }

    mutating func finish(_ id: UUID) -> Ticket? {
        guard current?.id == id else { return nil }
        current = nil
        return startNext()
    }

    mutating func cancelWaiting(_ id: UUID) -> Bool {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return false }
        waiting.remove(at: i)
        return true
    }

    mutating func setMaintenanceAllowed(_ allowed: Bool) -> Ticket? {
        maintenanceAllowed = allowed
        return startNext()
    }

    private mutating func startNext() -> Ticket? {
        guard current == nil, !waiting.isEmpty else { return nil }
        let interactive = waiting.firstIndex(where: { $0.priority == .interactive })
        guard let i = interactive ?? (maintenanceAllowed ? waiting.startIndex : nil) else { return nil }
        let next = waiting.remove(at: i)
        current = next
        return next
    }
}

/// Admission globale, commune au compute et à la présentation. La seule
/// relance est la remise d'un permis ou une demande explicite ; pas de
/// timer, polling, file bloquante ou sémaphore sur MainActor.
@MainActor
final class RenderEnergyScheduler {
    static let shared = RenderEnergyScheduler()
    // Une seule acquisition de drawable en attente, indépendante du compute.
    // Le permis global GPU ne couvre que préparation et soumission.
    static let drawableAdmission = RenderEnergyScheduler()
    private var queue = RenderEnergyQueue()
    private var continuations: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var interactions: Set<UUID> = []
    private var environmentAllowed = true

    func setInteraction(_ id: UUID, active: Bool) {
        if active { interactions.insert(id) } else { interactions.remove(id) }
        updateAdmission()
    }

    func setEnvironmentAllowed(_ allowed: Bool) {
        environmentAllowed = allowed
        updateAdmission()
    }

    private func updateAdmission() {
        grant(queue.setMaintenanceAllowed(environmentAllowed && interactions.isEmpty))
    }

    func owns(_ permit: UUID) -> Bool { queue.current?.id == permit }

    /// Une transition thermique ou un contact Pencil peut arriver pendant
    /// l'acquisition asynchrone d'un drawable. Refuser avant soumission.
    func maySubmit(_ permit: UUID) -> Bool {
        guard let current = queue.current, current.id == permit, environmentAllowed else { return false }
        return current.priority == .interactive || interactions.isEmpty
    }

    func acquire(_ priority: RenderEnergyQueue.Priority) async throws -> UUID {
        try Task.checkCancellation()
        let id = UUID()
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                continuations[id] = continuation
                grant(queue.enqueue(.init(id: id, priority: priority)))
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
        guard accepted else { throw CancellationError() }
        if Task.isCancelled {
            release(id)
            throw CancellationError()
        }
        return id
    }

    func release(_ id: UUID) { grant(queue.finish(id)) }

    private func cancel(_ id: UUID) {
        if queue.cancelWaiting(id) { continuations.removeValue(forKey: id)?.resume(returning: false) }
    }

    private func grant(_ ticket: RenderEnergyQueue.Ticket?) {
        guard let ticket else { return }
        continuations.removeValue(forKey: ticket.id)?.resume(returning: true)
    }
}

/// Reçu GPU et reçu du drawable sont indépendants : aucun des deux seul
/// ne permet de masquer le rendu de référence. Identité obsolète ignorée.
struct RenderPresentationGate: Sendable {
    private(set) var token = UUID()
    private var gpu = false
    private var drawable = false
    var isReady: Bool { gpu && drawable }

    mutating func invalidate() {
        token = UUID()
        gpu = false
        drawable = false
    }

    mutating func completedGPU(_ id: UUID) {
        if id == token { gpu = true }
    }

    mutating func completedDrawable(_ id: UUID) {
        if id == token { drawable = true }
    }
}
