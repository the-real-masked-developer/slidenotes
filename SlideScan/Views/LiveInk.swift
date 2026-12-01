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
        let r = values.isEmpty ? 1 : min(max(values.reduce(0, +) / CGFloat(values.count) / size, 0.2), 2.5)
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

/// Aperçu du trait en cours (uniquement la zone visible, redessinée à chaque image).
final class LiveInkPreview: UIView {
    struct Sample {
        var p: CGPoint            // coordonnées du contenu (écran, zoom compris)
        var size: CGFloat         // épaisseur en coordonnées carnet
    }
    var samples: [Sample] = []
    var predicted: [Sample] = []
    var color: UIColor = .black
    var zoom: CGFloat = 1
    var widthRatio: CGFloat = 1   // épaisseur dessinée par PencilKit / taille du point (calibrée)
    var uniformWidth = false      // surligneur : un seul chemin d'épaisseur constante (pas de surimpression)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let all = samples + predicted
        guard let first = all.first else { return }
        let o = frame.origin
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - o.x, y: p.y - o.y) }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        if all.count == 1 {
            let r = max(first.size * widthRatio * zoom / 2, 0.5)
            let c = local(first.p)
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            return
        }
        if uniformWidth {
            ctx.setLineWidth(max(first.size * widthRatio * zoom, 1))
            ctx.addLines(between: all.map { local($0.p) })
            ctx.strokePath()
            return
        }
        for i in 1..<all.count {
            ctx.setLineWidth(max((all[i - 1].size + all[i].size) / 2 * widthRatio * zoom, 0.6))
            ctx.move(to: local(all[i - 1].p))
            ctx.addLine(to: local(all[i].p))
            ctx.strokePath()
        }
    }
}

/// Tracé stabilisé en temps réel : filtre adaptatif + points intermédiaires (coalescés) + points anticipés.
/// À la levée du stylet, le trait devient un trait PencilKit normal (une seule fois, un seul « annuler »).
@MainActor
final class LiveInkController: NSObject, UIGestureRecognizerDelegate {
    let gesture = InkCaptureGesture()
    weak var canvas: PKCanvasView?                         // toile de la page en cours d'écriture
    /// Toile de la page sous le stylet (une toile par page).
    var canvasFor: ((UITouch) -> PKCanvasView?)?
    /// Partie visible de cette toile (l'aperçu ne couvre que l'écran : peu de mémoire, rendu rapide).
    var visibleRect: ((PKCanvasView) -> CGRect)?

    struct Config {
        var inkType: PKInk.InkType
        var color: UIColor
        var width: CGFloat
        var amount: Double
        var straight: Bool
    }
    /// Fourni par la toile au début de chaque trait (outil, couleur, épaisseur, réglage).
    var config: (() -> Config?)?

    private struct Point {
        var p: CGPoint            // coordonnées du contenu (avant division par le zoom)
        var t: TimeInterval
        var size: CGFloat         // épaisseur, coordonnées carnet
        var force: CGFloat
        var azimuth: CGFloat
        var altitude: CGFloat
    }

    private let preview = LiveInkPreview(frame: .zero)
    private var filter = OneEuroFilter(amount: 0)
    private var current: Config?
    private var points: [Point] = []
    private var rawStart: CGPoint = .zero
    private var lastRaw: Point?
    private var smoothedSize: CGFloat?
    private var zoom: CGFloat = 1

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

    private func sample(_ t: UITouch, in view: UIView) -> Point {
        let cfg = current
        let force: CGFloat = t.type == .pencil && t.maximumPossibleForce > 0 ? min(t.force / t.maximumPossibleForce, 1) : 0.5
        let w = cfg?.width ?? 3
        var factor: CGFloat = 1                                  // bille, surligneur : épaisseur régulière
        if cfg?.inkType == .pen { factor = 0.45 + 0.95 * force }          // pinceau : s'épaissit en appuyant
        else if cfg?.inkType == .fountainPen { factor = 0.6 + 0.7 * force } // plume
        // Épaisseur de l'aperçu = celle des traits de PencilKit (rapport appris sur les traits précédents).
        let learned = cfg.map { Self.sizeRatio($0.inkType) } ?? 1
        return Point(p: t.preciseLocation(in: view), t: t.timestamp, size: w * factor * learned,
                     force: t.type == .pencil ? t.force : 1,
                     azimuth: t.type == .pencil ? t.azimuthAngle(in: view) : 0,
                     altitude: t.type == .pencil ? t.altitudeAngle : .pi / 2)
    }

    private func smooth(_ raw: Point) -> Point {
        var p = raw
        if !(current?.straight ?? false) { p.p = filter.filter(raw.p, at: raw.t) }
        // L'épaisseur est lissée elle aussi (pas de « grumeaux » dus à la pression).
        let s = smoothedSize.map { $0 + 0.35 * (raw.size - $0) } ?? raw.size
        smoothedSize = s
        p.size = s
        return p
    }

    // MARK: Geste

    private func begin(_ t: UITouch, _ e: UIEvent) -> Bool {
        if let find = canvasFor { canvas = find(t) }        // aucun trait entre deux pages
        guard let canvas, let cfg = config?() else { return false }
        current = cfg
        zoom = max(canvas.zoomScale, 0.01)
        filter = OneEuroFilter(amount: cfg.amount)
        smoothedSize = nil
        points = []
        let first = sample(t, in: canvas)
        rawStart = first.p
        lastRaw = first
        points.append(smooth(first))
        preview.frame = visibleRect?(canvas) ?? canvas.bounds   // zone visible, en coordonnées de la toile
        preview.zoom = zoom
        preview.color = cfg.color
        preview.uniformWidth = cfg.inkType == .marker
        preview.widthRatio = InkCalibration.ratio(cfg.inkType)
        if preview.superview !== canvas { canvas.addSubview(preview) }
        canvas.bringSubviewToFront(preview)
        render(predicted: [])
        return true
    }

    private func move(_ t: UITouch, _ e: UIEvent) {
        guard let canvas, current != nil else { return }
        for c in e.coalescedTouches(for: t) ?? [t] {
            let raw = sample(c, in: canvas)
            lastRaw = raw
            points.append(smooth(raw))
        }
        // Points anticipés par iOS : affichés tout de suite, jamais enregistrés.
        var f = filter
        var pred: [Point] = []
        for c in e.predictedTouches(for: t) ?? [] {
            var p = sample(c, in: canvas)
            if !(current?.straight ?? false) { p.p = f.filter(p.p, at: p.t) }
            p.size = smoothedSize ?? p.size
            pred.append(p)
        }
        render(predicted: pred)
    }

    private func end(_ t: UITouch, _ e: UIEvent) {
        guard let canvas, current != nil else { return }
        for c in e.coalescedTouches(for: t) ?? [t] {
            let raw = sample(c, in: canvas)
            lastRaw = raw
            points.append(smooth(raw))
        }
        if let raw = lastRaw, current?.straight != true { points.append(raw) }   // l'aperçu finit sous la pointe
        current = nil
        render(predicted: [])
        // Le trait définitif est celui enregistré par PencilKit (couche de capture) : l'aperçu reste affiché
        // jusqu'à ce qu'il soit posé (clearPreview), avec une sécurité si rien n'arrive.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.current == nil else { return }
            self.clearPreview()
        }
    }

    private func cancel() {
        current = nil
        points = []
        clearPreview()
    }

    /// Le trait PencilKit vient d'être posé : on retire l'aperçu (après une image, pour éviter tout clignotement).
    func clearPreview(afterFrame: Bool = false) {
        let clear = { [weak self] in
            guard let self, self.current == nil else { return }
            self.preview.samples = []
            self.preview.predicted = []
            self.preview.setNeedsDisplay()
        }
        if afterFrame { DispatchQueue.main.async(execute: clear) } else { clear() }
    }

    private func render(predicted: [Point]) {
        var shown = points
        if current?.straight == true, let a = points.first, let b = lastRaw {
            shown = [a, Point(p: b.p, t: b.t, size: a.size, force: a.force, azimuth: a.azimuth, altitude: a.altitude)]
        }
        preview.samples = shown.map { LiveInkPreview.Sample(p: $0.p, size: $0.size) }
        preview.predicted = current?.straight == true ? [] : predicted.map { LiveInkPreview.Sample(p: $0.p, size: $0.size) }
        preview.setNeedsDisplay()
    }

    // MARK: Épaisseur apprise sur les traits de PencilKit

    private static let learnKey = "liveInk.sizeRatio"

    /// Taille des points enregistrés par PencilKit / épaisseur de l'outil, par type d'encre (apprise trait après trait).
    static func sizeRatio(_ type: PKInk.InkType) -> CGFloat {
        let d = UserDefaults.standard.dictionary(forKey: learnKey) as? [String: Double]
        return CGFloat(d?[type.rawValue] ?? 1)
    }

    static func learn(from stroke: PKStroke, toolWidth: CGFloat) {
        guard toolWidth > 0 else { return }
        let sizes = stroke.path.map(\.size.width).sorted()
        guard !sizes.isEmpty else { return }
        let ratio = Double(sizes[sizes.count / 2] / toolWidth)
        guard ratio.isFinite, ratio > 0.05, ratio < 20 else { return }
        var d = (UserDefaults.standard.dictionary(forKey: learnKey) as? [String: Double]) ?? [:]
        let key = stroke.ink.inkType.rawValue
        d[key] = d[key].map { $0 * 0.6 + ratio * 0.4 } ?? ratio
        UserDefaults.standard.set(d, forKey: learnKey)
    }

    // MARK: Lissage du trait PencilKit

    /// Lisse la position des points d'un trait enregistré par PencilKit (même filtre que l'aperçu).
    /// Épaisseur, pression, inclinaison, opacité et horodatage restent ceux de PencilKit.
    static func stabilize(_ stroke: PKStroke, amount: Double, zoom: CGFloat) -> PKStroke {
        let pts = Array(stroke.path)
        guard pts.count > 2, amount > 0.02 else { return stroke }
        let z = max(zoom, 0.01)
        var f = OneEuroFilter(amount: amount)
        var out = pts.map { p -> PKStrokePoint in
            let q = f.filter(CGPoint(x: p.location.x * z, y: p.location.y * z), at: p.timeOffset)
            return PKStrokePoint(location: CGPoint(x: q.x / z, y: q.y / z), timeOffset: p.timeOffset, size: p.size,
                                 opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude)
        }
        // Rattrapage : le trait finit exactement là où le stylet s'est levé.
        if let last = out.last, let raw = pts.last, hypot(raw.location.x - last.location.x, raw.location.y - last.location.y) > 0.2 {
            for k in 1...3 {
                let a = CGFloat(k) / 3
                out.append(PKStrokePoint(location: CGPoint(x: last.location.x + (raw.location.x - last.location.x) * a,
                                                           y: last.location.y + (raw.location.y - last.location.y) * a),
                                         timeOffset: raw.timeOffset + 0.001 * Double(k), size: raw.size, opacity: raw.opacity,
                                         force: raw.force, azimuth: raw.azimuth, altitude: raw.altitude))
            }
        }
        var s = stroke
        s.path = PKStrokePath(controlPoints: out, creationDate: stroke.path.creationDate)
        return s
    }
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
