#if !targetEnvironment(simulator)
import SwiftUI
import Metal
import QuartzCore

/// Deux montages au plus : le dernier drawable affiché et son successeur
/// transparent. Les deux utilisent le présentateur Metal existant et ses
/// deux reçus (GPU + drawable). Le commit final est une seule transaction CA.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
final class MetalAtomicInkPresenter: UIView {
    private struct Frame {
        let view: MetalPlaneUIView
        let request: MetalPlaneRequest
        let revision: UInt64
    }

    private var active: Frame?
    private var pending: Frame?
    private var generation = UUID()
    private var failedKey: MetalPlaneRequest.Key?
    private var failedRevision: UInt64?
    private weak var source: PageMarkerSource?
    private var native = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(source: PageMarkerSource, native: Bool, request: MetalPlaneRequest?,
                revision: UInt64, eligible: Bool, allowsWork: Bool) {
        self.source = source
        self.native = native
        guard eligible else {
            discardAll()
            return
        }

        // La seule exception à l'invalidation de révision est un ajout
        // couvert par son overlay réel, explicitement admis par la source.
        let retained = source.inkPresentation.retainsPrevious(revision: revision)
        if let active, !retained, active.revision != revision || !source.metalInkExact {
            discardActive()
        }
        // Un masque de gomme ou une autre géométrie ne doit jamais laisser
        // l'ancienne image non masquée visible.
        if let active, active.revision == revision,
           let request, active.request.key != request.key {
            // Les mêmes annotations au nouveau niveau de zoom peuvent
            // garder leur ancien drawable. Un masque ne le peut pas.
            let qualityOnly = source.metalInkExact && source.erasure == nil &&
                active.request.erasure == nil &&
                RenderViewportRegion.covers(active.request.coveredViewport,viewport:source.markerViewport)
            if !qualityOnly { discardActive() }
        }

        if let pending, pending.revision != revision || pending.request.key != request?.key {
            discardPending()
        }
        guard let request else { return }
        if failedRevision == revision, failedKey == request.key { return }
        if let active, active.revision == revision, active.request.key == request.key { return }
        if pending != nil { return }
        guard allowsWork else { return }

        let child = MetalPlaneUIView(frame: CGRect(origin: request.origin, size: request.size))
        let next = Frame(view: child, request: request, revision: revision)
        pending = next
        let token = generation
        addSubview(child)
        child.update(request, show: false) { [weak self, weak child] key in
            guard let self, let child, self.generation == token,
                  let frame = self.pending, frame.view === child else { return }
            if key == request.key { self.publish(frame, token: token) }
            else if key == nil { self.failed(token: token, revision: revision) }
        }
    }

    private func publish(_ next: Frame, token: UUID) {
        guard generation == token, pending?.view === next.view, window != nil,
              let source, source.writingRevision == next.revision,
              source.metalInkScale == next.request.scale,
              source.markerVisible, native != source.needsComposite,
              next.request.key.mask == source.erasure.map({ ObjectIdentifier($0) }) else {
            discardPending()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        next.view.update(next.request, show: true) { _ in }
        // Ne pas faire disparaître l'overlay avant la confirmation du
        // nouveau drawable. L'acquittement rappelle PageCell synchroniquement.
        if source.acknowledgeMetalInk(revision:next.revision,scale:next.request.scale,native:native,
                                       coverage:next.request.coveredViewport) {
            discardActive()
            active = next
            pending = nil
        } else {
            discardPending()
        }
        CATransaction.commit()
    }

    private func failed(token: UUID, revision: UInt64) {
        guard generation == token else { return }
        failedKey = pending?.request.key
        failedRevision = revision
        discardPending()
        // Préparer le repli exact à la demande, avant de libérer l'ancien
        // montage. Aucun retry en boucle et aucun retrait sur un timer.
        if let source, source.writingRevision == revision {
            source.invalidateMetalInk()
        }
        discardActive()
    }

    private func discardPending() {
        generation = UUID()
        let old = pending
        pending = nil
        old?.view.suspend()
        old?.view.removeFromSuperview()
    }

    private func discardActive() {
        let old = active
        active = nil
        old?.view.suspend()
        old?.view.removeFromSuperview()
    }

    func discardAll() {
        failedKey = nil
        failedRevision = nil
        discardPending()
        discardActive()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { discardAll() }
    }
}

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalAtomicInkHost: UIViewRepresentable {
    let source: PageMarkerSource
    let native: Bool
    let request: MetalPlaneRequest?
    let revision: UInt64
    let eligible: Bool
    let allowsWork: Bool

    func makeUIView(context: Context) -> MetalAtomicInkPresenter {
        MetalAtomicInkPresenter(frame: .zero)
    }

    func updateUIView(_ uiView: MetalAtomicInkPresenter, context: Context) {
        uiView.update(source: source, native: native, request: request,
                      revision: revision, eligible: eligible, allowsWork: allowsWork)
    }

    static func dismantleUIView(_ uiView: MetalAtomicInkPresenter, coordinator: ()) {
        uiView.discardAll()
    }
}
#endif
