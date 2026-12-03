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

/// Moteur d'écriture maison PenEngineV2 (par défaut ; toujours pour le surligneur).
/// - Entrée : tous les points du stylet (coalescés) + points anticipés par iOS, sans aucun filtre en temps réel :
///   la pointe du trait reste exactement sous le stylet (aucune latence).
/// - Lissage façon GoodNotes : le tracé est rééchantillonné (1 pt d'écran) puis lissé par une moyenne gaussienne
///   centrée, dont la largeur suit le curseur (0 % = tracé brut, 100 % = courbes très arrondies). La fenêtre se
///   resserre aux extrémités : début et pointe ne bougent pas, la partie déjà écrite s'arrondit à mesure qu'on avance.
/// - Aperçu : dessin vectoriel (calque Core Animation) en coordonnées d'écran → net à tous les zooms, très rapide.
/// - Trait final : encre « stylo » de PencilKit, mêmes points et mêmes épaisseurs que l'aperçu.
/// - Formes : stylet immobile 0,5 s → ligne, cercle, rectangle, triangle, ajustables tant que le stylet est posé.
@MainActor
final class InkEngine: NSObject, UIGestureRecognizerDelegate {
    let gesture = InkCaptureGesture()

    /// Toile de la page (trait final), vue de la page (coordonnées d'écran) et calque d'aperçu.
    struct Target { let ink: PKCanvasView; let host: UIView; let layer: CAShapeLayer; let zoom: CGFloat }
    var target: ((UITouch) -> Target?)?

    enum Nib { case ballpoint, fountain, brush, highlighter }

    struct Config {
        var inkType: PKInk.InkType   // encre du trait final
        var nib: Nib
        var color: UIColor
        var width: CGFloat           // épaisseur visible voulue, en points de page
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
    /// Point prêt à dessiner : position lissée (page) et épaisseur visible (page).
    private struct Dot { var p: CGPoint; var w: CGFloat; var t: TimeInterval; var az: CGFloat; var alt: CGFloat }

    private var cfg: Config?
    private var tgt: Target?
    private var samples: [Sample] = []
    private var created = Date()
    private var t0: TimeInterval = 0
    private var lastMove: TimeInterval = 0
    private var lastMovePoint: CGPoint = .zero
    private var holdTimer: Timer?
    private var shape: PKStroke?                 // forme reconnue (encore ajustable tant que le stylet est posé)
    private var shapeBase: PKStroke?             // forme au moment de la reconnaissance
    private var shapeAnchor: CGPoint = .zero     // point fixe (origine du trait)
    private var shapeRef: CGPoint = .zero        // position du stylet au moment de la reconnaissance
    private var ratio: CGFloat = 1               // épaisseur dessinée par PencilKit / taille du point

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

    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Échantillons

    private func sample(_ t: UITouch) -> Sample? {
        guard let tgt else { return nil }
        let pencil = t.type == .pencil
        let force: CGFloat = pencil && t.maximumPossibleForce > 0 ? min(t.force / t.maximumPossibleForce, 1) : 0.5
        let z = max(tgt.zoom, 0.01)
        let loc = t.preciseLocation(in: tgt.host)
        return Sample(p: CGPoint(x: loc.x / z, y: loc.y / z), t: t.timestamp, force: force,
                      azimuth: pencil ? t.azimuthAngle(in: tgt.host) : 0,
                      altitude: pencil ? t.altitudeAngle : .pi / 2)
    }

    private func add(_ s: Sample) {
        if let last = samples.last, hypot(s.p.x - last.p.x, s.p.y - last.p.y) < 0.01 { return }
        samples.append(s)
        let z = max(tgt?.zoom ?? 1, 0.01)
        if hypot(s.p.x - lastMovePoint.x, s.p.y - lastMovePoint.y) * z > 2.5 {
            lastMove = CACurrentMediaTime()
            lastMovePoint = s.p
        }
    }

    // MARK: Lissage et épaisseurs

    /// Rééchantillonnage à pas constant (en points de page) : le lissage dépend de la distance, pas de la vitesse.
    private func resample(_ list: [Sample], step: CGFloat) -> [Sample] {
        guard list.count > 1 else { return list }
        var out = [list[0]]
        var carry: CGFloat = 0
        for i in 1..<list.count {
            let a = list[i - 1], b = list[i]
            let d = hypot(b.p.x - a.p.x, b.p.y - a.p.y)
            guard d > 0 else { continue }
            var pos = step - carry
            while pos < d {
                let k = pos / d
                out.append(Sample(p: CGPoint(x: a.p.x + (b.p.x - a.p.x) * k, y: a.p.y + (b.p.y - a.p.y) * k),
                                  t: a.t + (b.t - a.t) * Double(k), force: a.force + (b.force - a.force) * k,
                                  azimuth: b.azimuth, altitude: b.altitude))
                pos += step
            }
            carry = d - (pos - step)
        }
        if let last = list.last, let o = out.last, hypot(last.p.x - o.p.x, last.p.y - o.p.y) > 0.001 { out.append(last) }
        return out
    }

    /// Moyenne gaussienne centrée, fenêtre resserrée aux extrémités (début et pointe fixes).
    private func gaussian(_ v: [CGPoint], sigma: CGFloat) -> [CGPoint] {
        guard sigma >= 0.35, v.count > 2 else { return v }
        let r = Int((sigma * 2.5).rounded(.up))
        let w = (0...r).map { k in exp(-CGFloat(k * k) / (2 * sigma * sigma)) }
        let n = v.count
        var out = v
        for i in 1..<(n - 1) {
            let rr = min(r, i, n - 1 - i)
            var x: CGFloat = 0, y: CGFloat = 0, sum: CGFloat = 0
            for k in -rr...rr {
                let wk = w[abs(k)]
                x += v[i + k].x * wk; y += v[i + k].y * wk; sum += wk
            }
            out[i] = CGPoint(x: x / sum, y: y / sum)
        }
        return out
    }

    private func gaussian1D(_ v: [CGFloat], sigma: CGFloat) -> [CGFloat] {
        guard sigma >= 0.35, v.count > 2 else { return v }
        let r = Int((sigma * 2.5).rounded(.up))
        let w = (0...r).map { k in exp(-CGFloat(k * k) / (2 * sigma * sigma)) }
        let n = v.count
        var out = v
        for i in 0..<n {
            var acc: CGFloat = 0, sum: CGFloat = 0
            for k in max(-r, -i)...min(r, n - 1 - i) { let wk = w[abs(k)]; acc += v[i + k] * wk; sum += wk }
            out[i] = acc / sum
        }
        return out
    }

    /// Points lissés et épaisseurs, prêts pour l'aperçu et pour le trait final.
    private func dots(from list: [Sample]) -> [Dot] {
        guard let cfg, let first = list.first else { return [] }
        let z = max(tgt?.zoom ?? 1, 0.01)
        var src = list
        if cfg.straight, let last = list.last {
            var a = first, b = last
            a.force = first.force; b.force = first.force
            src = [a, b]
        }
        let step = 1 / z                                   // 1 point d'écran
        let rs = resample(src, step: step)
        let sigma = CGFloat(cfg.smoothing) * 10            // en points d'écran : 0 → aucun lissage, 100 % → ≈ 10 pt
        let pts = cfg.straight ? rs.map(\.p) : gaussian(rs.map(\.p), sigma: sigma)
        let forces = gaussian1D(rs.map(\.force), sigma: 6)
        let n = pts.count
        var widths = [CGFloat](repeating: cfg.width, count: n)
        switch cfg.nib {
        case .highlighter:
            break
        case .ballpoint:
            if cfg.pressure { for i in 0..<n { widths[i] = cfg.width * (0.88 + 0.24 * forces[i]) } }
        case .brush:
            for i in 0..<n {
                let f = cfg.pressure ? forces[i] : 0.5
                widths[i] = cfg.width * (0.35 + 1.3 * f)
            }
        case .fountain:
            // Plume biseautée : large quand on trace perpendiculairement au bec, fine dans son axe.
            var factors = [CGFloat](repeating: 1, count: n)
            for i in 0..<n {
                let a = pts[max(i - 3, 0)], b = pts[min(i + 3, n - 1)]
                let dir = atan2(b.y - a.y, b.x - a.x)
                let nib = cfg.tilt && rs[i].azimuth != 0 ? rs[i].azimuth + .pi / 2 : -.pi / 4
                let f = 0.3 + 0.7 * abs(sin(dir - nib))
                factors[i] = f * (cfg.pressure ? 0.75 + 0.5 * forces[i] : 1)
            }
            factors = gaussian1D(factors, sigma: 3)
            for i in 0..<n { widths[i] = cfg.width * 1.35 * factors[i] }
        }
        return (0..<n).map { i in Dot(p: pts[i], w: max(widths[i], 0.08), t: rs[i].t, az: rs[i].azimuth, alt: rs[i].altitude) }
    }

    /// Trait PencilKit (encre « stylo ») avec exactement ces points et ces épaisseurs.
    private func stroke(from d: [Dot]) -> PKStroke? {
        guard let cfg, let first = d.first else { return nil }
        var list = d
        if list.count == 1 { var q = first; q.p.x += 0.05; q.t += 0.001; list.append(q) }   // un point reste visible
        // Un point sur deux suffit (pas d'un demi-point d'écran) : fichiers plus légers, même rendu.
        let kept = list.enumerated().filter { $0.offset % 2 == 0 || $0.offset == list.count - 1 }.map(\.element)
        let pts = kept.map { s in
            PKStrokePoint(location: s.p, timeOffset: max(s.t - t0, 0), size: CGSize(width: s.w / ratio, height: s.w / ratio),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(cfg.inkType, color: cfg.color),
                        path: PKStrokePath(controlPoints: pts, creationDate: created), transform: .identity, mask: nil)
    }

    // MARK: Aperçu vectoriel

    private func render(_ d: [Dot]) {
        guard let tgt, let cfg else { return }
        let z = tgt.zoom
        let layer = tgt.layer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard !d.isEmpty else { layer.path = nil; return }
        let path = CGMutablePath()
        let constant = d.allSatisfy { abs($0.w - d[0].w) < 0.01 }
        if constant {
            // Épaisseur constante : un simple tracé à bouts ronds (le plus rapide).
            path.move(to: CGPoint(x: d[0].p.x * z, y: d[0].p.y * z))
            if d.count == 1 { path.addLine(to: CGPoint(x: d[0].p.x * z + 0.01, y: d[0].p.y * z)) }
            for q in d.dropFirst() { path.addLine(to: CGPoint(x: q.p.x * z, y: q.p.y * z)) }
            layer.fillColor = nil
            layer.strokeColor = cfg.color.cgColor
            layer.lineWidth = d[0].w * z
            layer.lineCap = .round
            layer.lineJoin = .round
        } else {
            // Épaisseur variable : union de « gélules » entre points voisins (toutes dans le même sens).
            for i in 0..<d.count {
                let a = CGPoint(x: d[i].p.x * z, y: d[i].p.y * z), ra = d[i].w * z / 2
                if i == d.count - 1 {
                    if d.count == 1 { path.addArc(center: a, radius: ra, startAngle: 0, endAngle: 2 * .pi, clockwise: false) }
                    break
                }
                let b = CGPoint(x: d[i + 1].p.x * z, y: d[i + 1].p.y * z), rb = d[i + 1].w * z / 2
                Self.addCapsule(path, a, ra, b, rb)
            }
            layer.fillColor = cfg.color.cgColor
            layer.strokeColor = nil
            layer.lineWidth = 0
        }
        layer.path = path
    }

    private static func addCapsule(_ path: CGMutablePath, _ a: CGPoint, _ ra: CGFloat, _ b: CGPoint, _ rb: CGFloat) {
        let dx = b.x - a.x, dy = b.y - a.y
        let d = hypot(dx, dy)
        if d <= abs(ra - rb) + 0.0001 {
            let (c, r) = ra >= rb ? (a, ra) : (b, rb)
            path.move(to: CGPoint(x: c.x + r, y: c.y))
            path.addArc(center: c, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
            path.closeSubpath()
            return
        }
        let phi = atan2(dy, dx)
        let alpha = acos(min(max((ra - rb) / d, -1), 1))
        let bStart = phi - alpha, bEnd = phi + alpha
        path.move(to: CGPoint(x: b.x + rb * cos(bStart), y: b.y + rb * sin(bStart)))
        path.addArc(center: b, radius: rb, startAngle: bStart, endAngle: bEnd, clockwise: false)
        path.addLine(to: CGPoint(x: a.x + ra * cos(bEnd), y: a.y + ra * sin(bEnd)))
        path.addArc(center: a, radius: ra, startAngle: bEnd, endAngle: bStart + 2 * .pi, clockwise: false)
        path.closeSubpath()
    }

    /// Points d'une forme (trait PencilKit) → points à dessiner.
    private func dots(of stroke: PKStroke) -> [Dot] {
        stroke.path.map { pt in
            let p = pt.location.applying(stroke.transform)
            return Dot(p: p, w: pt.size.width * ratio, t: 0, az: 0, alt: .pi / 2)
        }
    }

    private func clear() {
        guard let layer = tgt?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.path = nil
        CATransaction.commit()
    }

    // MARK: Geste

    private func begin(_ t: UITouch, _ e: UIEvent) -> Bool {
        guard let target = target?(t), let c = config?() else { return false }
        tgt = target
        cfg = c
        shapeBase = nil
        shape = nil
        ratio = InkCalibration.ratio(c.inkType)
        samples = []
        created = Date()
        guard let first = sample(t) else { return false }
        t0 = first.t
        lastMovePoint = first.p
        lastMove = CACurrentMediaTime()
        add(first)
        render(dots(from: samples))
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
              let raw = stroke(from: dots(from: samples)), let s = ShapeSnapper.snap(raw, held: true) else { return }
        shape = s
        shapeBase = s
        shapeAnchor = s.path.first?.location ?? samples[0].p
        shapeRef = samples.last?.p ?? shapeAnchor
        holdTimer?.invalidate()
        render(dots(of: s))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func move(_ t: UITouch, _ e: UIEvent) {
        guard cfg != nil else { return }
        if let base = shapeBase {
            // Comme Procreate : la forme suit le stylet (l'origine reste fixe ; taille et angle suivent la pointe).
            guard let p = sample(t)?.p else { return }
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
            render(dots(of: s))
            return
        }
        for c in e.coalescedTouches(for: t) ?? [t] { if let s = sample(c) { add(s) } }
        // Points anticipés : affichés tout de suite pour coller à la pointe, jamais enregistrés.
        let predicted = (e.predictedTouches(for: t) ?? []).compactMap { sample($0) }
        render(dots(from: samples + predicted))
    }

    private func end(_ t: UITouch, _ e: UIEvent) {
        holdTimer?.invalidate()
        guard let target = tgt, cfg != nil else { return }
        var final: PKStroke?
        var isShape = false
        if let s = shape {
            final = s; isShape = true
        } else {
            for co in e.coalescedTouches(for: t) ?? [t] { if let s = sample(co) { add(s) } }
            final = stroke(from: dots(from: samples))
        }
        cfg = nil
        if let final { onFinish?(final, target.ink, isShape) }
        // L'aperçu s'efface une fois le trait définitif affiché (même rendu : pas de saut).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.cfg == nil else { return }
            self.clear()
        }
    }

    private func cancel() {
        holdTimer?.invalidate()
        cfg = nil
        samples = []
        clear()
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
