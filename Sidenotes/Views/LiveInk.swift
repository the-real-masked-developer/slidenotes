import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit

/// Filtre « One Euro » (Casiez et al., 2012) : passe-bas dont la fréquence de coupure monte avec la vitesse.
/// Lent → tremblements gommés ; rapide → presque aucun retard. Appliqué en coordonnées écran (ressenti identique
/// quel que soit le zoom).
struct OneEuroFilter {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double = 1.0
    private var value: CGPoint?
    private var velocity = CGVector.zero
    private var time: TimeInterval?

    /// `amount` : 0…1 (curseur « stabilisation du trait »). Réglage calé par simulation sur des tracés d'écriture :
    /// à 45 %, ≈ 1 pt d'écart à vitesse normale et tremblement divisé par ≈ 3.
    init(amount: Double) {
        let s = min(max(amount, 0), 1)
        minCutoff = 25 * pow(0.15, s)
        beta = 0.3 * pow(0.25, s)
    }

    private static func alpha(_ cutoff: Double, _ dt: Double) -> CGFloat {
        let tau = 1 / (2 * Double.pi * cutoff)
        return CGFloat(1 / (1 + tau / dt))
    }

    mutating func filter(_ p: CGPoint, at t: TimeInterval) -> CGPoint {
        guard let v = value, let last = time else {
            value = p; time = t
            return p
        }
        let dt = max(t - last, 1.0 / 480)
        let ad = Self.alpha(dCutoff, dt)
        let raw = CGVector(dx: (p.x - v.x) / dt, dy: (p.y - v.y) / dt)
        velocity = CGVector(dx: velocity.dx + ad * (raw.dx - velocity.dx), dy: velocity.dy + ad * (raw.dy - velocity.dy))
        let cutoff = minCutoff + beta * Double(hypot(velocity.dx, velocity.dy))
        let a = Self.alpha(cutoff, dt)
        let out = CGPoint(x: v.x + a * (p.x - v.x), y: v.y + a * (p.y - v.y))
        value = out
        time = t
        return out
    }
}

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

/// Capte le stylet (et le doigt si « Dessiner avec le doigt ») pour le tracé stabilisé.
final class InkCaptureGesture: UIGestureRecognizer {
    var onBegin: ((UITouch, UIEvent) -> Bool)?
    var onMove: ((UITouch, UIEvent) -> Void)?
    var onEnd: ((UITouch, UIEvent) -> Void)?
    var onCancel: (() -> Void)?
    private var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracked != nil {
            // Un 2e doigt arrive : c'est un défilement ou un zoom, pas un trait.
            onCancel?()
            tracked = nil
            state = .cancelled
            return
        }
        guard let t = touches.first, onBegin?(t, event) == true else { state = .failed; return }
        tracked = t
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        onMove?(t, event)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        onEnd?(t, event)
        tracked = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        onCancel?()
        tracked = nil
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
    }
}

/// Moteur d'écriture maison (stabilisation activée, et toujours pour le surligneur).
/// - Entrée : tous les points du stylet (coalescés) + points anticipés par iOS pour l'affichage.
/// - Lissage : filtre adaptatif One Euro (fort quand on écrit lentement, presque nul quand on écrit vite).
/// - Rendu : l'aperçu en direct ET le trait final sont dessinés par le même moteur (PencilKit), avec les mêmes
///   points et la même épaisseur : ce qu'on voit pendant le geste est exactement ce qui reste.
/// - Formes : stylet immobile 0,5 s → ligne, cercle, rectangle, triangle (aussi « trait droit si on maintient »).
@MainActor
final class InkEngine: NSObject, UIGestureRecognizerDelegate {
    let gesture = InkCaptureGesture()

    /// Toile de la page (trait final) et toile d'aperçu de la même page (coordonnées de page).
    struct Target { let ink: PKCanvasView; let preview: PKCanvasView; let zoom: CGFloat }
    var target: ((UITouch) -> Target?)?

    struct Config {
        var inkType: PKInk.InkType
        var color: UIColor
        var width: CGFloat           // épaisseur voulue, en points de page
        var smoothing: Double        // 0…1
        var straight: Bool
        var shapes: Bool
        var pressure: Bool
        var tilt: Bool
        var highlighter: Bool
    }
    var config: (() -> Config?)?
    /// Trait terminé (déjà transformé en forme si le stylet a été maintenu).
    var onFinish: ((PKStroke, PKCanvasView, _ isShape: Bool) -> Void)?

    private struct Sample {
        var p: CGPoint               // coordonnées de page
        var t: TimeInterval
        var force: CGFloat           // 0…1
        var azimuth: CGFloat
        var altitude: CGFloat
    }

    private var cfg: Config?
    private var tgt: Target?
    private var filter = OneEuroFilter(amount: 0)
    private var samples: [Sample] = []
    private var lastRaw: Sample?
    private var smoothedForce: CGFloat?
    private var created = Date()
    private var t0: TimeInterval = 0
    private var lastMove: TimeInterval = 0
    private var lastMovePoint: CGPoint = .zero
    private var holdTimer: Timer?
    private var shape: PKStroke?                 // forme reconnue (encore ajustable tant que le stylet est posé)
    private var shapeBase: PKStroke?             // forme au moment de la reconnaissance
    private var shapeAnchor: CGPoint = .zero     // point fixe (origine du trait)
    private var shapeRef: CGPoint = .zero        // position du stylet au moment de la reconnaissance
    private var sizeScale: CGFloat = 1

    override init() {
        super.init()
        gesture.delegate = self
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        gesture.onBegin = { [weak self] t, e in self?.begin(t, e) ?? false }
        gesture.onMove = { [weak self] t, e in self?.move(t, e) }
        gesture.onEnd = { [weak self] t, e in self?.end(t, e) }
        gesture.onCancel = { [weak self] in self?.cancel() }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Échantillons

    private func sample(_ t: UITouch, in view: UIView) -> Sample {
        let pencil = t.type == .pencil
        let force: CGFloat = pencil && t.maximumPossibleForce > 0 ? min(t.force / t.maximumPossibleForce, 1) : 0.4
        // La toile d'aperçu est zoomée nativement : ses coordonnées sont celles de la page × zoom.
        let z = max(tgt?.zoom ?? 1, 0.01)
        let loc = t.preciseLocation(in: view)
        return Sample(p: CGPoint(x: loc.x / z, y: loc.y / z), t: t.timestamp, force: force,
                      azimuth: pencil ? t.azimuthAngle(in: view) : 0,
                      altitude: pencil ? t.altitudeAngle : .pi / 2)
    }

    private func filtered(_ raw: Sample, with f: inout OneEuroFilter) -> Sample {
        var s = raw
        let z = max(tgt?.zoom ?? 1, 0.01)
        if (cfg?.smoothing ?? 0) > 0.02 {
            let q = f.filter(CGPoint(x: raw.p.x * z, y: raw.p.y * z), at: raw.t)   // lissage en coordonnées écran
            s.p = CGPoint(x: q.x / z, y: q.y / z)
        }
        return s
    }

    private func add(_ raw: Sample) {
        var s = filtered(raw, with: &filter)
        // Pression lissée : pas de « grumeaux » d'épaisseur.
        let f = smoothedForce.map { $0 + 0.3 * (raw.force - $0) } ?? raw.force
        smoothedForce = f
        s.force = f
        samples.append(s)
        lastRaw = raw
        let z = max(tgt?.zoom ?? 1, 0.01)
        if hypot(raw.p.x - lastMovePoint.x, raw.p.y - lastMovePoint.y) * z > 2.5 {
            lastMove = CACurrentMediaTime()
            lastMovePoint = raw.p
        }
    }

    private func size(_ s: Sample) -> CGFloat {
        guard let cfg else { return 2 }
        var factor: CGFloat = 1
        if cfg.pressure && !cfg.highlighter {
            factor = cfg.inkType == .fountainPen ? 0.55 + 0.9 * s.force : 0.85 + 0.35 * s.force
        }
        return max(cfg.width * factor * sizeScale, 0.3)
    }

    private func point(_ s: Sample) -> PKStrokePoint {
        let tilt = cfg?.tilt ?? true
        let w = size(s)
        return PKStrokePoint(location: s.p, timeOffset: max(s.t - t0, 0), size: CGSize(width: w, height: w),
                             opacity: 1, force: 1,
                             azimuth: tilt ? s.azimuth : 0, altitude: tilt ? s.altitude : .pi / 2)
    }

    private func stroke(from list: [Sample]) -> PKStroke? {
        guard let cfg, let first = list.first else { return nil }
        var pts = list
        if cfg.straight, let last = pts.last {
            pts = (0...16).map { k in
                let a = CGFloat(k) / 16
                var s = last
                s.p = CGPoint(x: first.p.x + (last.p.x - first.p.x) * a, y: first.p.y + (last.p.y - first.p.y) * a)
                s.t = first.t + (last.t - first.t) * Double(a)
                s.force = first.force
                return s
            }
        } else if pts.count == 1 {
            var q = first; q.p.x += 0.15; q.t += 0.001
            pts.append(q)                                         // un simple point reste visible
        }
        return PKStroke(ink: PKInk(cfg.inkType, color: cfg.color),
                        path: PKStrokePath(controlPoints: pts.map(point), creationDate: created),
                        transform: .identity, mask: nil)
    }

    private func show(_ s: PKStroke?) {
        guard let preview = tgt?.preview else { return }
        preview.drawing = s.map { PKDrawing(strokes: [$0]) } ?? PKDrawing()
    }

    // MARK: Geste

    private func begin(_ t: UITouch, _ e: UIEvent) -> Bool {
        guard let target = target?(t), let c = config?() else { return false }
        tgt = target
        cfg = c
        shapeBase = nil
        sizeScale = 1 / InkCalibration.ratio(c.inkType)       // épaisseur dessinée = épaisseur choisie
        filter = OneEuroFilter(amount: c.smoothing)
        samples = []
        smoothedForce = nil
        shape = nil
        created = Date()
        let first = sample(t, in: target.preview)
        t0 = first.t
        lastMovePoint = first.p
        lastMove = CACurrentMediaTime()
        add(first)
        show(stroke(from: samples))
        holdTimer?.invalidate()
        if c.shapes {
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHold() }
            }
        }
        return true
    }

    /// Stylet immobile 0,5 s : le trait devient une forme propre, tout de suite visible.
    private func checkHold() {
        guard shape == nil, cfg != nil, samples.count > 3, CACurrentMediaTime() - lastMove >= 0.5,
              let raw = stroke(from: samples), let s = ShapeSnapper.snap(raw, held: true) else { return }
        shape = s
        shapeBase = s
        shapeAnchor = s.path.first?.location ?? samples[0].p
        shapeRef = lastRaw?.p ?? samples.last?.p ?? shapeAnchor
        holdTimer?.invalidate()
        show(s)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func move(_ t: UITouch, _ e: UIEvent) {
        guard let target = tgt, cfg != nil else { return }
        if let base = shapeBase {
            // Comme Procreate : la forme suit le stylet (l'origine reste fixe ; taille et angle suivent la pointe).
            let p = sample(t, in: target.preview).p
            lastRaw?.p = p
            let v0 = CGVector(dx: shapeRef.x - shapeAnchor.x, dy: shapeRef.y - shapeAnchor.y)
            let v1 = CGVector(dx: p.x - shapeAnchor.x, dy: p.y - shapeAnchor.y)
            let l0 = hypot(v0.dx, v0.dy), l1 = hypot(v1.dx, v1.dy)
            guard l0 > 1 else { return }
            let scale = max(l1 / l0, 0.05)
            let angle = atan2(v1.dy, v1.dx) - atan2(v0.dy, v0.dx)
            let a = shapeAnchor
            let tr = CGAffineTransform(translationX: a.x, y: a.y).rotated(by: angle).scaledBy(x: scale, y: scale)
                .translatedBy(x: -a.x, y: -a.y)
            let pts = base.path.map { pt in
                PKStrokePoint(location: pt.location.applying(tr), timeOffset: pt.timeOffset, size: pt.size,
                              opacity: pt.opacity, force: pt.force, azimuth: pt.azimuth, altitude: pt.altitude)
            }
            var s = base
            s.path = PKStrokePath(controlPoints: pts, creationDate: base.path.creationDate)
            shape = s
            show(s)
            return
        }
        for c in e.coalescedTouches(for: t) ?? [t] { add(sample(c, in: target.preview)) }
        // Points anticipés : affichés tout de suite pour coller à la pointe, jamais enregistrés.
        var f = filter
        let predicted = (e.predictedTouches(for: t) ?? []).map { filtered(sample($0, in: target.preview), with: &f) }
        show(stroke(from: samples + predicted))
    }

    private func end(_ t: UITouch, _ e: UIEvent) {
        holdTimer?.invalidate()
        guard let target = tgt, let c = cfg else { return }
        var final: PKStroke?
        var isShape = false
        if let s = shape {
            final = s; isShape = true
        } else {
            for co in e.coalescedTouches(for: t) ?? [t] { add(sample(co, in: target.preview)) }
            // Rattrapage : le trait finit exactement là où le stylet s'est levé.
            if !c.straight, let raw = lastRaw, let last = samples.last,
               hypot(raw.p.x - last.p.x, raw.p.y - last.p.y) * target.zoom > 0.5 {
                for k in 1...3 {
                    let a = CGFloat(k) / 3
                    var q = last
                    q.p = CGPoint(x: last.p.x + (raw.p.x - last.p.x) * a, y: last.p.y + (raw.p.y - last.p.y) * a)
                    q.t = last.t + 0.002 * Double(k)
                    samples.append(q)
                }
            }
            final = stroke(from: samples)
        }
        cfg = nil
        if let final {
            show(final)
            onFinish?(final, target.ink, isShape)
        }
        // L'aperçu s'efface quand le trait définitif est affiché (même rendu : pas de saut).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.cfg == nil else { return }
            self.show(nil)
        }
    }

    private func cancel() {
        holdTimer?.invalidate()
        cfg = nil
        samples = []
        show(nil)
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
    init(onPencil: @escaping () -> Void) {
        self.onPencil = onPencil
        super.init(target: nil, action: nil)
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touches.contains(where: { $0.type == .pencil }) { onPencil() }
        state = .failed
    }
}
