import SwiftUI
import UIKit

/// Cadres globaux des seuls éléments sélectionnables, non des commandes.
struct SweepFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// SwiftUI DragGesture ne distingue pas le nombre de doigts. Un recognizer
/// UIKit fixé au ScrollView laisse les boutons et l'appui long à un doigt intacts.
struct TwoFingerSelectionBridge: UIViewRepresentable {
    let onSweep: (CGPoint, CGPoint) -> Void
    let onActive: (Bool) -> Void

    final class Anchor: UIView {
        weak var owner: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { owner?.detach() }
            else { DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.owner?.attach(from: self)
            } }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSweep: onSweep, onActive: onActive) }
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.owner = context.coordinator
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) {
        let c = context.coordinator
        c.onSweep = onSweep
        c.onActive = onActive
        DispatchQueue.main.async { [weak view, weak c] in
            if let view, let c { c.attach(from: view) }
        }
    }
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) {
        view.owner = nil
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        var onSweep: (CGPoint, CGPoint) -> Void
        var onActive: (Bool) -> Void
        private weak var scroll: UIScrollView?
        private var previousMaximum = Int.max
        private var previous: CGPoint?
        private lazy var pan: UIPanGestureRecognizer = {
            let g = UIPanGestureRecognizer(target: self, action: #selector(swept(_:)))
            g.minimumNumberOfTouches = 2
            g.maximumNumberOfTouches = 2
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            g.cancelsTouchesInView = true
            return g
        }()

        init(onSweep: @escaping (CGPoint, CGPoint) -> Void, onActive: @escaping (Bool) -> Void) {
            self.onSweep = onSweep
            self.onActive = onActive
        }

        func attach(from anchor: UIView) {
            guard anchor.window != nil else { return }
            var parent = anchor.superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard let target = parent as? UIScrollView, target !== scroll else { return }
            detach()
            scroll = target
            previousMaximum = target.panGestureRecognizer.maximumNumberOfTouches
            target.panGestureRecognizer.maximumNumberOfTouches = 1
            target.addGestureRecognizer(pan)
        }

        func detach() {
            if let scroll {
                scroll.removeGestureRecognizer(pan)
                scroll.panGestureRecognizer.maximumNumberOfTouches = previousMaximum
            }
            scroll = nil
            if previous != nil { onActive(false) }
            previous = nil
        }

        @objc private func swept(_ gesture: UIPanGestureRecognizer) {
            guard let window = scroll?.window else { return }
            let point = gesture.location(in: window)
            switch gesture.state {
            case .began:
                onActive(true)
                let offset = gesture.translation(in: window)
                onSweep(CGPoint(x: point.x - offset.x, y: point.y - offset.y), point)
                previous = point
            case .changed:
                if let previous { onSweep(previous, point) }
                previous = point
            case .ended:
                if let previous { onSweep(previous, point) }
                previous = nil
                onActive(false)
            case .cancelled, .failed:
                if previous != nil { onActive(false) }
                previous = nil
            default: break
            }
        }
    }
}
