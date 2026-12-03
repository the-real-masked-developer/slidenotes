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

/// Moteur d'écriture maison PenEngineV3 (par défaut ; toujours pour le surligneur).
///
/// Objectif : écrire comme sur du papier. Aucune latence, des courbes propres, un trait net à tous les zooms.
/// - Entrée : tous les points du stylet (coalescés, jusqu'à 240 par seconde) + points anticipés par iOS pour l'affichage.
///   Aucun filtre en temps réel : la pointe du trait reste exactement sous le stylet.
/// - Lissage façon GoodNotes : rééchantillonnage à pas constant (1 pt d'écran), puis moyenne gaussienne centrée
///   (0 % = tracé brut, 100 % = courbes très arrondies). La fenêtre se resserre aux extrémités : le début et la pointe
///   ne bougent pas, la partie déjà écrite s'arrondit pendant qu'on avance.
/// - Coût constant : seuls les derniers points (fenêtre de lissage) sont recalculés à chaque image ; le reste du trait
///   est figé en morceaux qui ne bougent plus. Un trait très long reste aussi fluide qu'un trait court.
/// - Aperçu dessiné par PencilKit dans une toile de même géométrie que la page (zoom natif) : net, et **exactement**
///   le rendu du trait final (même moteur de rendu, mêmes points, mêmes épaisseurs) : aucun changement au lever.
/// - Pointes : bille (régulière), plume (bec biseauté : épaisse en travers, fine dans l'axe), pinceau (selon l'appui),
///   surligneur (pointe ronde, en mode « produit » : colore le papier et teinte l'encre sans jamais la masquer).
/// - Formes : stylet immobile 0,5 s → ligne, cercle, rectangle, triangle, ajustables tant que le stylet est posé.
@MainActor
final class InkEngine: NSObject, UIGestureRecognizerDelegate {
    let gesture = InkCaptureGesture()

    /// Toile de la page (trait final), vue de la page (coordonnées d'écran) et toile d'aperçu de la page
    /// (même géométrie que la toile de la page : l'aperçu a exactement le rendu du trait final).
    struct Target {
        let ink: PKCanvasView; let host: UIView; let preview: PKCanvasView; let zoom: CGFloat
        /// Surligneur en mode « produit » (comme un vrai fluo : l'encre dessous reste foncée et lisible).
        var multiply = false
    }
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
    /// Point prêt à dessiner : position lissée et épaisseur visible (coordonnées de page).
    private struct Dot { var p: CGPoint; var w: CGFloat; var t: TimeInterval }

    // Trait en cours
    private var cfg: Config?
    private var tgt: Target?
    private var samples: [Sample] = []           // points réels du stylet
    private var rs: [Sample] = []                // points réels rééchantillonnés (pas constant)
    private var rsCarry: CGFloat = 0             // distance parcourue depuis le dernier point rééchantillonné
    private var frozen: [Dot] = []               // points définitifs (ne changeront plus)
    private var drawnUpTo = 0                    // points définitifs déjà posés dans des calques figés
    private var step: CGFloat = 1                // pas de rééchantillonnage (page) = 1 pt d'écran
    private var radius = 0                       // demi-fenêtre du lissage (en pas)
    private var kernel: [CGFloat] = [1]
    private var settle = 20                      // points à la fin du trait encore susceptibles de bouger
    private var created = Date()
    private var t0: TimeInterval = 0
    private var lastMove: TimeInterval = 0
    private var lastMovePoint: CGPoint = .zero
    private var holdTimer: Timer?
    private var shape: PKStroke?                 // forme reconnue (encore ajustable tant que le stylet est posé)
    private var shapeBase: PKStroke?
    private var shapeAnchor: CGPoint = .zero
    private var shapeRef: CGPoint = .zero
    private var ratio: CGFloat = 1               // épaisseur dessinée par PencilKit / taille du point

    private static let forceKernel = kernelFor(sigma: 6)
    private static let nibKernel = kernelFor(sigma: 3)
    private static func kernelFor(sigma: CGFloat) -> [CGFloat] {
        guard sigma >= 0.35 else { return [1] }
        let r = Int((sigma * 2.5).rounded(.up))
        return (0...r).map { k in exp(-CGFloat(k * k) / (2 * sigma * sigma)) }
    }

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
        // Mesures d'encre faites tout de suite : le premier trait ne marque aucun temps d'arrêt.
        DispatchQueue.main.async {
            _ = InkCalibration.ratio(.pen)
            _ = InkCalibration.ratio(.monoline)
        }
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

    private static func lerp(_ a: Sample, _ b: Sample, _ k: CGFloat) -> Sample {
        Sample(p: CGPoint(x: a.p.x + (b.p.x - a.p.x) * k, y: a.p.y + (b.p.y - a.p.y) * k),
               t: a.t + (b.t - a.t) * Double(k), force: a.force + (b.force - a.force) * k,
               azimuth: b.azimuth, altitude: b.altitude)
    }

    /// Prolonge une liste rééchantillonnée de a à b (pas constant `step`).
    private func extend(_ list: inout [Sample], carry: inout CGFloat, from a: Sample, to b: Sample) {
        let d = hypot(b.p.x - a.p.x, b.p.y - a.p.y)
        guard d > 0 else { return }
        var pos = step - carry
        while pos <= d {
            list.append(Self.lerp(a, b, pos / d))
            pos += step
        }
        carry = d - (pos - step)
    }

    private func add(_ s: Sample) {
        if let prev = samples.last {
            if hypot(s.p.x - prev.p.x, s.p.y - prev.p.y) < 0.005 { return }
            extend(&rs, carry: &rsCarry, from: prev, to: s)
        } else {
            rs = [s]; rsCarry = 0
        }
        samples.append(s)
        let z = max(tgt?.zoom ?? 1, 0.01)
        if hypot(s.p.x - lastMovePoint.x, s.p.y - lastMovePoint.y) * z > 2.5 {
            lastMove = CACurrentMediaTime()
            lastMovePoint = s.p
        }
    }

    // MARK: Lissage et épaisseurs (fin du trait seulement)

    /// Fin du trait, à partir de l'indice `base` : points réels rééchantillonnés, puis points anticipés, puis la pointe exacte.
    private func tailList(base: Int, extra: [Sample]) -> [Sample] {
        var list = Array(rs[min(base, rs.count)...])
        guard var prev = samples.last else { return list }
        var carry = rsCarry
        for s in extra {
            if hypot(s.p.x - prev.p.x, s.p.y - prev.p.y) < 0.005 { continue }
            extend(&list, carry: &carry, from: prev, to: s)
            prev = s
        }
        if let last = list.last, hypot(prev.p.x - last.p.x, prev.p.y - last.p.y) > step * 0.2 { list.append(prev) }
        return list
    }

    /// Points dessinables pour les indices [from, fin) ; `L[j]` = point rééchantillonné d'indice `base + j`.
    private func computeDots(_ L: [Sample], base: Int, from: Int) -> [Dot] {
        guard let cfg else { return [] }
        let n = base + L.count
        guard from < n else { return [] }
        @inline(__always) func at(_ i: Int) -> Sample { L[i - base] }

        // 1. Positions lissées (moyenne gaussienne centrée, fenêtre resserrée aux extrémités).
        let s0 = max(base, from - 12)
        var P = [CGPoint](repeating: .zero, count: n - s0)
        for i in s0..<n {
            let rr = min(radius, i, n - 1 - i, i - base)
            if rr <= 0 { P[i - s0] = at(i).p; continue }
            var x: CGFloat = 0, y: CGFloat = 0, sum: CGFloat = 0
            for k in -rr...rr {
                let w = kernel[abs(k)], q = at(i + k).p
                x += q.x * w; y += q.y * w; sum += w
            }
            P[i - s0] = CGPoint(x: x / sum, y: y / sum)
        }
        @inline(__always) func pos(_ i: Int) -> CGPoint { P[min(max(i, s0), n - 1) - s0] }

        // 2. Pression lissée (pas de « grumeaux » d'épaisseur).
        func force(_ i: Int) -> CGFloat {
            let K = Self.forceKernel, r = K.count - 1
            var acc: CGFloat = 0, sum: CGFloat = 0
            for k in max(-r, base - i)...min(r, n - 1 - i) { let w = K[abs(k)]; acc += at(i + k).force * w; sum += w }
            return sum > 0 ? acc / sum : 0.5
        }

        // 3. Plume : facteur d'épaisseur selon l'angle entre le trait et le bec, lissé.
        var nib: [CGFloat] = []
        var nibStart = from
        if cfg.nib == .fountain {
            nibStart = max(s0, from - 8)
            nib = (nibStart..<n).map { i in
                let a = pos(i - 3), b = pos(i + 3)
                let dir = atan2(b.y - a.y, b.x - a.x)
                let az = at(i).azimuth
                let bec = cfg.tilt && az != 0 ? az + .pi / 2 : -.pi / 4
                return 0.28 + 0.72 * abs(sin(dir - bec))
            }
        }
        func nibFactor(_ i: Int) -> CGFloat {
            let K = Self.nibKernel, r = K.count - 1
            var acc: CGFloat = 0, sum: CGFloat = 0
            for k in max(-r, nibStart - i)...min(r, n - 1 - i) { let w = K[abs(k)]; acc += nib[i + k - nibStart] * w; sum += w }
            return sum > 0 ? acc / sum : 1
        }

        let z = max(tgt?.zoom ?? 1, 0.01)
        let wScreen = cfg.width * z
        var out: [Dot] = []
        out.reserveCapacity(n - from)
        for i in from..<n {
            var w = cfg.width
            switch cfg.nib {
            case .highlighter:
                break
            case .ballpoint:
                if cfg.pressure { w *= 0.88 + 0.24 * force(i) }
            case .brush:
                let f = cfg.pressure ? force(i) : 0.5
                w *= 0.3 + 1.4 * f
            case .fountain:
                w *= 1.35 * nibFactor(i) * (cfg.pressure ? 0.78 + 0.44 * force(i) : 1)
            }
            // Attaque douce du pinceau et de la plume (comme une vraie encre qui se pose).
            if cfg.nib == .brush || cfg.nib == .fountain {
                let ramp = max(6, wScreen * 1.5)
                w *= min(1, 0.35 + 0.65 * CGFloat(i) / ramp)
            }
            out.append(Dot(p: pos(i), w: max(w, 0.05), t: at(i).t))
        }
        return out
    }

    /// Tous les points du trait réel (sans anticipation), du début à la pointe.
    private func allDots() -> [Dot] {
        guard cfg != nil, !samples.isEmpty else { return [] }
        if cfg?.straight == true { return straightDots(to: samples.last!) }
        let base = max(0, frozen.count - radius - 40)
        return frozen + computeDots(tailList(base: base, extra: []), base: base, from: frozen.count)
    }

    /// Ligne droite du point de départ à la pointe.
    private func straightDots(to tip: Sample) -> [Dot] {
        guard var a = samples.first, let cfg else { return [] }
        var b = tip
        b.force = a.force; a.force = samples[0].force
        var list = [a]
        var carry: CGFloat = 0
        extend(&list, carry: &carry, from: a, to: b)
        if let last = list.last, hypot(b.p.x - last.p.x, b.p.y - last.p.y) > step * 0.2 { list.append(b) }
        return list.map { Dot(p: $0.p, w: cfg.width, t: $0.t) }
    }

    // MARK: Aperçu (dessiné par PencilKit : exactement le même rendu que le trait final)

    /// Morceaux figés du trait en cours (ne changent plus) : seule la fin du trait est redessinée à chaque image.
    private var chunks: [PKStroke] = []

    private func showPreview(_ strokes: [PKStroke]) {
        tgt?.preview.drawing = PKDrawing(strokes: strokes)
    }

    /// Met à jour l'aperçu : fige ce qui ne bougera plus, redessine seulement la fin du trait.
    private func refresh(predicted: [Sample]) {
        guard let cfg else { return }
        if cfg.straight, let tip = predicted.last ?? samples.last {
            showPreview(stroke(from: straightDots(to: tip)).map { [$0] } ?? [])
            return
        }
        let base = max(0, frozen.count - radius - 40)
        let live = computeDots(tailList(base: base, extra: predicted), base: base, from: frozen.count)
        // Points devenus définitifs : assez loin de la pointe pour que le lissage ne les touche plus.
        let limit = max(0, rs.count - 1 - settle)
        let newFinal = max(0, min(limit - frozen.count, live.count))
        if newFinal > 0 { frozen.append(contentsOf: live[0..<newFinal]) }
        if cfg.highlighter {
            // Surligneur transparent : un seul trait (des morceaux qui se chevauchent fonceraient).
            showPreview(stroke(from: frozen + live[newFinal...]).map { [$0] } ?? [])
            return
        }
        if frozen.count - drawnUpTo >= 64, let chunk = stroke(from: Array(frozen[max(drawnUpTo - 1, 0)..<frozen.count])) {
            chunks.append(chunk)
            drawnUpTo = frozen.count
        }
        let tailDots = Array(frozen[max(drawnUpTo - 1, 0)...]) + live[newFinal...]
        showPreview(chunks + (stroke(from: tailDots).map { [$0] } ?? []))
    }

    private func showShape(_ s: PKStroke) { showPreview([s]) }

    // MARK: Trait final

    /// Trait PencilKit avec exactement ces points et ces épaisseurs.
    private func stroke(from d: [Dot]) -> PKStroke? {
        guard let cfg, let first = d.first else { return nil }
        var list = d
        if list.count == 1 { var q = first; q.p.x += 0.05; q.t += 0.001; list.append(q) }   // un point reste visible
        // Un point sur deux suffit (pas de 2 pt d'écran) : fichiers plus légers, même rendu.
        let kept = list.enumerated().filter { $0.offset % 2 == 0 || $0.offset == list.count - 1 }.map(\.element)
        let pts = kept.map { s in
            PKStrokePoint(location: s.p, timeOffset: max(s.t - t0, 0), size: CGSize(width: s.w / ratio, height: s.w / ratio),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(cfg.inkType, color: cfg.color),
                        path: PKStrokePath(controlPoints: pts, creationDate: created), transform: .identity, mask: nil)
    }

    // MARK: Geste

    private func begin(_ t: UITouch, _ e: UIEvent) -> Bool {
        guard let target = target?(t), let c = config?() else { return false }
        tgt = target
        cfg = c
        shape = nil
        shapeBase = nil
        ratio = InkCalibration.ratio(c.inkType)
        let z = max(target.zoom, 0.01)
        step = 1 / z
        let sigma = CGFloat(min(max(c.smoothing, 0), 1)) * 10      // en pas (= points d'écran) : 0 → brut, 100 % → 10 pt
        kernel = Self.kernelFor(sigma: sigma)
        radius = kernel.count - 1
        settle = radius + 20
        samples = []
        chunks = []
        rs = []
        rsCarry = 0
        frozen = []
        drawnUpTo = 0
        created = Date()

        // Surligneur : aperçu en mode « produit », comme le surligneur une fois posé.
        target.preview.layer.compositingFilter = c.highlighter && target.multiply ? "multiplyBlendMode" : nil

        guard let first = sample(t) else { return false }
        t0 = first.t
        lastMovePoint = first.p
        lastMove = CACurrentMediaTime()
        add(first)
        refresh(predicted: [])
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
              let raw = stroke(from: allDots()), let s = ShapeSnapper.snap(raw, held: true) else { return }
        shape = s
        shapeBase = s
        shapeAnchor = s.path.first?.location ?? samples[0].p
        shapeRef = samples.last?.p ?? shapeAnchor
        holdTimer?.invalidate()
        showShape(s)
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
            showShape(s)
            return
        }
        for c in e.coalescedTouches(for: t) ?? [t] { if let s = sample(c) { add(s) } }
        // Points anticipés : affichés tout de suite pour coller à la pointe, jamais enregistrés.
        refresh(predicted: (e.predictedTouches(for: t) ?? []).compactMap { sample($0) })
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
            final = stroke(from: allDots())
        }
        cfg = nil
        if let final { onFinish?(final, target.ink, isShape) }
        // L'aperçu s'efface une fois le trait définitif affiché (même rendu : aucun saut). Si un nouveau trait a déjà
        // commencé sur cette page, il a remplacé l'aperçu : on n'y touche pas.
        let canvas = target.preview
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            if self.cfg == nil || self.tgt?.preview !== canvas { canvas.drawing = PKDrawing() }
        }
    }

    private func cancel() {
        holdTimer?.invalidate()
        cfg = nil
        samples = []
        rs = []
        frozen = []
        chunks = []
        tgt?.preview.drawing = PKDrawing()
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
