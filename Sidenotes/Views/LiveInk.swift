import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit

/// Épaisseur réellement dessinée par PencilKit pour un point de taille donnée, mesurée une fois par type d'encre :
/// l'aperçu en direct a ainsi exactement l'épaisseur du trait final.
@MainActor
enum InkCalibration {
    private static var cache: [String: CGFloat] = [:]

    static func ratio(_ type: PKInk.InkType) -> CGFloat {
        if let r = cache[type.rawValue] { return r }
        let size: CGFloat = 12
        func measure(vertical: Bool) -> CGFloat? {
            let pts = (0...24).map { i -> PKStrokePoint in
                let d = 12 + CGFloat(i) * 4
                return PKStrokePoint(location: vertical ? CGPoint(x: 60, y: d) : CGPoint(x: d, y: 60),
                                     timeOffset: Double(i) * 0.01, size: CGSize(width: size, height: size),
                                     opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let stroke = PKStroke(ink: PKInk(type, color: .black), path: PKStrokePath(controlPoints: pts, creationDate: Date()),
                                  transform: .identity, mask: nil)
            var image = UIImage()
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = PKDrawing(strokes: [stroke]).image(from: CGRect(x: 0, y: 0, width: 120, height: 120), scale: 1)
            }
            guard let cg = image.cgImage else { return nil }
            let w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            var count = 0
            for k in 0..<(vertical ? w : h) {
                let x = vertical ? k : w / 2, y = vertical ? h / 2 : k
                if px[(y * w + x) * 4 + 3] > 100 { count += 1 }
            }
            return count > 0 ? CGFloat(count) * CGFloat(w) / 120 : nil
        }
        let values = [measure(vertical: false), measure(vertical: true)].compactMap { $0 }
        // Mesure aberrante (rendu indisponible…) → rapport neutre : un trait ne doit jamais devenir invisible.
        var r = values.isEmpty ? 1 : values.reduce(0, +) / CGFloat(values.count) / size
        if !r.isFinite || r < 0.5 || r > 2 { r = 1 }
        cache[type.rawValue] = r
        return r
    }
}

/// Observe le stylet sans rien intercepter : le stylet a-t-il été maintenu immobile avant d'être levé ?
/// (Tracé natif : PencilKit n'enregistre pas de points pendant un maintien.)
final class HoldObserverGesture: UIGestureRecognizer {
    private(set) var heldAtEnd = false
    private var lastMove: TimeInterval = 0
    private var lastPoint: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        heldAtEnd = false
        lastMove = t.timestamp
        lastPoint = t.location(in: view)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        let p = t.location(in: view)
        if hypot(p.x - lastPoint.x, p.y - lastPoint.y) > 3 { lastMove = t.timestamp; lastPoint = p }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        heldAtEnd = t.timestamp - lastMove >= 0.45
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
}

/// Observe seulement : signale le premier contact d'un Apple Pencil, puis échoue (n'interrompt rien).
final class PencilSeenGesture: UIGestureRecognizer {
    private let onPencil: () -> Void
    private let onLift: () -> Void
    private var contact = false
    init(onPencil: @escaping () -> Void, onLift: @escaping () -> Void) {
        self.onPencil = onPencil
        self.onLift = onLift
        super.init(target: nil, action: nil)
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touches.contains(where: { $0.type == .pencil }) {
            contact = true
            onPencil()
        }
    }
    private func finish() {
        if contact { contact = false; onLift() }
        state = .failed
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish() }
    override func reset() {
        if contact { contact = false; onLift() }
        super.reset()
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}


/// Le lasso attend un vrai déplacement avant de reconnaître le tracé.
/// Un deuxième doigt invalide le lasso direct et libère le défilement/zoom.
final class LassoInputGesture: UIGestureRecognizer {
    var begin: ((UITouch, UIEvent) -> Bool)?
    var move: ((UITouch, UIEvent) -> Void)?
    var end: ((UITouch, UIEvent) -> Void)?
    var cancel: (() -> Void)?
    private var tracked: UITouch?
    private var origin = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let tracked {
            if tracked.type == .direct { abort() }
            return
        }
        guard touches.count == 1, let touch = touches.first, begin?(touch, event) == true else {
            state = .failed
            return
        }
        tracked = touch
        origin = touch.location(in: view)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        let p = touch.location(in: view)
        if state == .possible {
            guard hypot(p.x - origin.x, p.y - origin.y) >= 3 else { return }
            state = .began
        } else { state = .changed }
        move?(touch, event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        end?(touch, event)
        tracked = nil
        state = .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { abort() }
    private func abort() {
        cancel?()
        tracked = nil
        state = state == .possible ? .failed : .cancelled
    }
    override func reset() {
        if tracked != nil { cancel?() }
        tracked = nil
        super.reset()
    }
}
