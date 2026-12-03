import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import QuartzCore

/// GPen T : capture et géométrie indépendantes. Les stylos utilisent le même
/// rendu PencilKit en direct et à la validation ; le marqueur garde ses passes vectorielles.
@MainActor
final class GPenTEngine: NSObject, UIGestureRecognizerDelegate {
    let gesture = GPenTGesture()

    struct Configuration {
        let inkType: PKInk.InkType
        let nib: GPenTMath.Nib
        let color: UIColor
        let width: CGFloat
        let smoothing: CGFloat
        let straight: Bool
        let shapes: Bool
        let pressure: Bool
        let tilt: Bool
    }

    struct Destination {
        let ink: PKCanvasView
        let overlay: UIView
        let preview: PKCanvasView
        let zoom: CGFloat
    }

    var configuration: (() -> Configuration?)?
    var destination: ((UITouch) -> Destination?)?
    var onFinish: ((PKStroke, PKCanvasView, Bool) -> Void)?

    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
        let pressure: CGFloat
        let azimuth: CGFloat?
        let altitude: CGFloat?
    }

    private struct Dot {
        let point: CGPoint
        let time: TimeInterval
        let width: CGFloat
    }

    private var config: Configuration?
    private var target: Destination?
    private var real: [Sample] = []
    private var settled: [Dot] = []
    private var firstTime: TimeInterval = 0
    private var creationDate = Date()
    private var settledIndex = 0
    private var chunkLayers: [CAShapeLayer] = []
    private var activeLayer: CAShapeLayer?
    private var markerTracker: MarkerPassTracker?
    private var markerPoints: [CGPoint] = []
    private var markerIndex = 0
    private var movementTime: CFTimeInterval = 0
    private var movementPoint: CGPoint = .zero
    private var holdTimer: Timer?
    private var snapped: GPenTMath.Shape?
    private var adjustedShape: [CGPoint]?
    private var shapeReference: CGPoint = .zero
    private var pressureEstimate: CGFloat = 0.5
    private var frameLink: CADisplayLink?

    override init() {
        super.init()
        gesture.delegate = self
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        gesture.begin = { [weak self] t, e in self?.start(t, e) ?? false }
        gesture.move = { [weak self] t, e in self?.move(t, e) }
        gesture.end = { [weak self] t, e in self?.end(t, e) }
        gesture.cancel = { [weak self] in self?.cancel() }
    }

    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Un seul redraw de stylo par rafraîchissement écran, même si plusieurs
    /// événements coalescés arrivent dans la même frame. Aucun timer au repos.
    private func startFrameLink() {
        let proxy = GPenTFrameTarget(engine: self)
        let link = CADisplayLink(target: proxy, selector: #selector(GPenTFrameTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        frameLink = link
    }

    private func stopFrameLink() {
        frameLink?.invalidate()
        frameLink = nil
    }

    fileprivate func flushPreview() {
        frameLink?.isPaused = true
        if config?.nib != .marker { show([]) }
    }

    func prepareCalibration(type: PKInk.InkType) {
        GPenTCalibration.prepare(type)
    }

    private func sample(_ touch: UITouch) -> Sample? {
        guard let target else { return nil }
        let p = touch.preciseLocation(in: target.overlay)
        let isPencil = touch.type == .pencil
        let rawPressure = isPencil && touch.maximumPossibleForce > 0 ? touch.force / touch.maximumPossibleForce : 0.5
        guard p.x.isFinite, p.y.isFinite, rawPressure.isFinite, touch.timestamp.isFinite else { return nil }
        return Sample(point: CGPoint(x: p.x / target.zoom, y: p.y / target.zoom), time: touch.timestamp,
                      pressure: min(max(rawPressure, 0), 1),
                      azimuth: isPencil ? touch.azimuthAngle(in: target.overlay) : nil,
                      altitude: isPencil ? touch.altitudeAngle : nil)
    }

    private func append(_ s: Sample) {
        if let last = real.last {
            guard s.time >= last.time else { return }
            // Les coalescés peuvent répéter le dernier échantillon de l'événement précédent.
            if GPenTMath.distance(s.point, last.point) < 0.01 && abs(s.pressure - last.pressure) < 0.015 { return }
        }
        real.append(s)
        if let target, GPenTMath.distance(s.point, movementPoint) * target.zoom > 2 {
            movementPoint = s.point
            movementTime = CACurrentMediaTime()
        }
        settleAvailable()
    }

    private func makeDot(_ sample: Sample, at point: CGPoint, a: CGPoint, b: CGPoint, pressure: CGFloat) -> Dot {
        guard let c = config else { return Dot(point: point, time: sample.time, width: 1) }
        let direction = GPenTMath.distance(a, b) > 0.001 ? atan2(b.y - a.y, b.x - a.x) : 0
        let w = GPenTMath.width(c.nib, nominal: c.width, pressure: pressure, direction: direction,
                                azimuth: sample.azimuth, altitude: sample.altitude,
                                pressureEnabled: c.pressure, tiltEnabled: c.tilt)
        return Dot(point: point, time: sample.time, width: w)
    }

    /// Les deux derniers points des stylos restent provisoires ; les points
    /// précédents ne sont plus recalculés. Le marqueur conserve sa fenêtre historique.
    private func settleAvailable() {
        guard let c = config, let target else { return }
        let lookahead = c.nib == .marker ? 1 : 2
        while settledIndex + lookahead < real.count {
            let i = settledIndex, s = real[i]
            if c.nib == .marker {
                let a = real[max(i - 1, 0)].point, b = real[i + 1].point
                let p = i == 0 ? s.point : GPenTMath.center(a, s.point, b, amount: c.smoothing, zoom: target.zoom)
                pressureEstimate = i == 0 ? s.pressure : pressureEstimate * 0.45 + s.pressure * 0.55
                settled.append(makeDot(s, at: p, a: a, b: b, pressure: pressureEstimate))
            } else {
                var pressure = pressureEstimate
                let dot = penDot(at: i, pressure: &pressure, previousWidth: settled.last?.width)
                pressureEstimate = pressure
                settled.append(dot)
            }
            settledIndex += 1
        }
    }

    /// Même calcul pour les points figés et provisoires, avec une fenêtre qui
    /// se réduit naturellement à l'extrémité. La pointe réelle reste brute.
    private func penDot(at i: Int, pressure: inout CGFloat, previousWidth: CGFloat?) -> Dot {
        let s = real[i]
        guard let c = config, let target else {
            return Dot(point: s.point, time: s.time, width: 1)
        }
        let a = real[max(i - 1, 0)].point
        let b = real[min(i + 1, real.count - 1)].point
        let dt = i > 0 ? max(0, s.time - real[i - 1].time) : 0
        pressure = i == 0 ? s.pressure : GPenTMath.temporalBlend(
            previous: pressure, target: s.pressure, elapsed: dt,
            timeConstant: 0.012 + 0.018 * Double(c.smoothing))
        let p: CGPoint
        if i == 0 || i == real.count - 1 {
            p = s.point
        } else {
            p = GPenTMath.smoothCenter(a, s.point, b,
                                      outerLeft: i >= 2 ? real[i - 2].point : nil,
                                      outerRight: i + 2 < real.count ? real[i + 2].point : nil,
                                      amount: c.smoothing, zoom: target.zoom)
        }
        let dot = makeDot(s, at: p, a: a, b: b, pressure: pressure)
        guard c.nib != .ball, let previousWidth else { return dot }
        // L'orientation de plume ne doit pas provoquer de variation brutale
        // au changement de direction ; la bille reste strictement constante.
        let width = GPenTMath.temporalBlend(previous: previousWidth, target: dot.width,
                                            elapsed: dt, timeConstant: 0.010)
        return Dot(point: dot.point, time: dot.time, width: width)
    }

    private func tail(_ predicted: [Sample]) -> [Dot] {
        guard let c = config, let last = real.last else { return [] }
        var result: [Dot] = []
        var f = pressureEstimate
        if c.nib != .marker {
            var width = settled.last?.width
            for i in settledIndex..<real.count {
                let dot = penDot(at: i, pressure: &f, previousWidth: width)
                result.append(dot)
                width = dot.width
            }
            return result
        }
        var previous = real.count > 1 ? real[real.count - 2].point : last.point
        for s in [last] + predicted {
            f = f * 0.45 + s.pressure * 0.55
            result.append(makeDot(s, at: s.point, a: previous, b: s.point, pressure: f))
            previous = s.point
        }
        return result
    }

    private func makeLayer() -> CAShapeLayer {
        let l = CAShapeLayer()
        l.fillColor = config?.color.cgColor
        l.fillRule = .nonZero
        l.contentsScale = target?.overlay.window?.screen.scale ?? 2
        l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
        if let overlay = target?.overlay {
            l.frame = overlay.bounds
            overlay.layer.addSublayer(l)
        }
        return l
    }

    private func clearChunks() {
        for layer in chunkLayers { layer.removeFromSuperlayer() }
        chunkLayers.removeAll(keepingCapacity: true)
    }

    private func show(_ predicted: [Sample]) {
        guard let c = config, let target else { return }
        if c.nib != .marker {
            // Un seul trait continu, mêmes points, tailles, encre et zoom que la toile finale.
            // Les prédictions restent réservées au marqueur : aucun trait fantôme à la levée.
            let dots = penDots()
            if let current = stroke(dots) {
                target.preview.drawing = PKDrawing(strokes: [current])
            }
            return
        }
        guard let activeLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let shape = adjustedShape {
            clearChunks()
            if c.nib == .marker {
                activeLayer.path = GPenMarkerRenderer.roundPath(shape.map { CGPoint(x: $0.x * target.zoom, y: $0.y * target.zoom) }, width: c.width * target.zoom)
            }
            return
        }
        if c.straight, let first = real.first, let last = predicted.last ?? real.last {
            clearChunks()
            if c.nib == .marker {
                activeLayer.path = GPenMarkerRenderer.roundPath([first.point, last.point].map { CGPoint(x: $0.x * target.zoom, y: $0.y * target.zoom) }, width: c.width * target.zoom)
            }
            return
        }
        let live = tail(predicted)
        if c.nib == .marker {
            let z = target.zoom
            func path(_ points: [CGPoint]) -> CGPath {
                GPenMarkerRenderer.roundPath(points.map { CGPoint(x: $0.x * z, y: $0.y * z) }, width: c.width * z)
            }
            // Seuls les échantillons réels peuvent ouvrir une nouvelle couche.
            // La prédiction reste dans la dernière couche et n'est pas persistée.
            while markerIndex < settled.count {
                let point = settled[markerIndex].point
                if let split = markerTracker?.add(point) {
                    markerPoints.append(split)
                    let layer = makeLayer()
                    layer.path = path(markerPoints)
                    chunkLayers.append(layer)
                    markerPoints = [split]
                }
                markerPoints.append(point)
                markerIndex += 1
            }
            activeLayer.path = path(markerPoints + live.map(\.point))
            // La couche courante doit rester au-dessus des passages figés.
            if let parent = activeLayer.superlayer, parent.sublayers?.last !== activeLayer {
                activeLayer.removeFromSuperlayer()
                parent.addSublayer(activeLayer)
            }
            return
        }
    }

    private func penDots() -> [Dot] {
        if let adjustedShape { return shapeDots(adjustedShape) }
        if config?.straight == true, let a = real.first, let b = real.last {
            return shapeDots([a.point, b.point])
        }
        return settled + tail([])
    }

    private func shapeDots(_ pts: [CGPoint]) -> [Dot] {
        guard let c = config, let sample = real.first else { return [] }
        return pts.enumerated().map { i, p in
            Dot(point: p, time: sample.time + Double(i) * 0.004, width: c.width)
        }
    }

    private func start(_ t: UITouch, _ event: UIEvent) -> Bool {
        guard let c = configuration?(), let dest = destination?(t) else { return false }
        cancel()
        config = c
        target = dest
        creationDate = Date()
        guard let first = sample(t) else { cancel(); return false }
        firstTime = first.time
        movementTime = CACurrentMediaTime()
        movementPoint = first.point
        pressureEstimate = first.pressure
        if c.nib == .marker {
            activeLayer = makeLayer()
            markerTracker = MarkerPassTracker(width: c.width)
        } else {
            dest.preview.drawing = PKDrawing()
            startFrameLink()
        }
        append(first)
        show([])
        if c.shapes && !c.straight {
            let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHold() }
            }
            holdTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        return true
    }

    private func move(_ t: UITouch, _ event: UIEvent) {
        guard config != nil else { return }
        if let shape = snapped, let point = sample(t)?.point {
            let a = shape.anchor, ref = shapeReference
            let r = GPenTMath.distance(a, ref)
            if r > 0.001 {
                let scale = max(0.05, GPenTMath.distance(a, point) / r)
                let angle = atan2(point.y - a.y, point.x - a.x) - atan2(ref.y - a.y, ref.x - a.x)
                let tr = CGAffineTransform(translationX: a.x, y: a.y).rotated(by: angle)
                    .scaledBy(x: scale, y: scale).translatedBy(x: -a.x, y: -a.y)
                adjustedShape = shape.points.map { $0.applying(tr) }
            }
            show([])
            return
        }
        let before = real.count
        for co in event.coalescedTouches(for: t) ?? [t] { if let s = sample(co) { append(s) } }
        if let s = sample(t) { append(s) }
        if config?.nib != .marker {
            // Les stylos n'utilisent pas les prédictions ; éviter également de
            // reconstruire un PKDrawing quand UIKit répète les mêmes mesures.
            if real.count != before { frameLink?.isPaused = false }
            return
        }
        let last = real.last?.time ?? 0
        // Une courte prévision seulement ; ne jamais la sauvegarder ni la stabiliser.
        let prediction = (event.predictedTouches(for: t) ?? []).compactMap { sample($0) }
            .filter { $0.time > last && $0.time - last <= 0.025 }
        show(Array(prediction.prefix(6)))
    }

    private func checkHold() {
        guard snapped == nil, let target, CACurrentMediaTime() - movementTime >= 0.48,
              let shape = GPenTMath.snap(real.map(\.point), zoom: target.zoom) else { return }
        snapped = shape
        adjustedShape = shape.points
        shapeReference = real.last?.point ?? shape.anchor
        holdTimer?.invalidate()
        holdTimer = nil
        show([])
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func stroke(_ dots: [Dot]) -> PKStroke? {
        guard let c = config, let first = dots.first else { return nil }
        var list = dots
        if list.count == 1 { list.append(Dot(point: CGPoint(x: first.point.x + 0.01, y: first.point.y), time: first.time + 0.001, width: first.width)) }
        return Self.makeStroke(type: c.inkType, color: c.color,
                               samples: list.map { ($0.point, max(0, $0.time - firstTime), $0.width) },
                               created: creationDate, calibrate: c.nib != .marker)
    }

    /// Fabrique commune à l'aperçu, au trait final et au test raster sur simulateur.
    static func makeStroke(type: PKInk.InkType, color: UIColor,
                           samples: [(CGPoint, TimeInterval, CGFloat)], created: Date,
                           calibrate: Bool = true) -> PKStroke {
        let curve = calibrate ? GPenTCalibration.curve(type) : nil
        let ratio = InkCalibration.ratio(type)
        let points = samples.map { point, time, width in
            let size = curve?.size(for: width) ?? width / ratio
            return PKStrokePoint(location: point, timeOffset: time,
                          size: CGSize(width: size, height: size),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(type, color: color),
                        path: PKStrokePath(controlPoints: points, creationDate: created), transform: .identity, mask: nil)
    }

    private func end(_ t: UITouch, _ event: UIEvent) {
        guard let dest = target, let c = config else { cancel(); return }
        stopFrameLink()
        holdTimer?.invalidate()
        holdTimer = nil
        if snapped == nil {
            for co in event.coalescedTouches(for: t) ?? [] where co.phase == .moved || co.phase == .began {
                if let s = sample(co) { append(s) }
            }
            // UIKit peut fournir une pression nulle à la levée : ce n'est pas un nouvel appui.
            // Conserver le dernier échantillon de contact, sauf si la position a réellement avancé.
            if let s = sample(t), let last = real.last,
               GPenTMath.distance(s.point, last.point) > 0.01 {
                append(Sample(point: s.point, time: s.time,
                              pressure: GPenTMath.contactPressure(s.pressure, previous: last.pressure, lifting: true),
                              azimuth: last.azimuth, altitude: last.altitude))
            }
        }
        let dots = penDots()
        let shape = snapped != nil
        let final = stroke(dots)
        if c.nib == .marker { show([]) }
        else if let final { dest.preview.drawing = PKDrawing(strokes: [final]) }
        let layers = chunkLayers + (activeLayer.map { [$0] } ?? [])
        // Le rendu final est confié à la page une seule fois.
        config = nil
        chunkLayers = []
        activeLayer = nil
        target = nil
        real.removeAll(keepingCapacity: true)
        settled.removeAll(keepingCapacity: true)
        if let final { onFinish?(final, dest.ink, shape) }
        let preview = dest.preview
        let wasMarker = c.nib == .marker
        DispatchQueue.main.async { [weak self] in
            if !wasMarker, self?.target?.preview !== preview { preview.drawing = PKDrawing() }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layers.forEach { $0.removeFromSuperlayer() }
            CATransaction.commit()
        }
    }

    private func cancel() {
        stopFrameLink()
        holdTimer?.invalidate()
        holdTimer = nil
        target?.preview.drawing = PKDrawing()
        clearChunks()
        activeLayer?.removeFromSuperlayer()
        activeLayer = nil
        config = nil
        target = nil
        real.removeAll(keepingCapacity: true)
        settled.removeAll(keepingCapacity: true)
        settledIndex = 0
        markerIndex = 0
        markerTracker = nil
        markerPoints.removeAll(keepingCapacity: true)
        snapped = nil
        adjustedShape = nil
    }
}

/// Le display link retient ce proxy, pas le moteur ni le carnet.
@MainActor
private final class GPenTFrameTarget: NSObject {
    weak var engine: GPenTEngine?
    init(engine: GPenTEngine) { self.engine = engine }
    @objc func tick(_ link: CADisplayLink) {
        guard let engine else { link.invalidate(); return }
        engine.flushPreview()
    }
}

/// Calibration GPen T, indépendante de la calibration historique de Claude.
/// Un atlas raster par type d'encre, partagé entre aperçu et trait final.
/// Mesure par couverture alpha (y compris les pixels antialiasés).
@MainActor
private enum GPenTCalibration {
    private static var cache: [String: GPenTMath.WidthCalibration] = [:]
    private static var scheduled: Set<String> = []

    static func prepare(_ type: PKInk.InkType) {
        let key = type.rawValue
        guard cache[key] == nil, scheduled.insert(key).inserted else { return }
        DispatchQueue.main.async {
            _ = curve(type)
            scheduled.remove(key)
        }
    }

    static func curve(_ type: PKInk.InkType) -> GPenTMath.WidthCalibration? {
        let key = type.rawValue
        if let stored = cache[key] { return stored.isUsable ? stored : nil }
        let sizes: [CGFloat] = [0.2, 0.35, 0.6, 0.9, 1.4, 2, 3, 4.5, 6.5, 9, 13, 20, 32]
        let band: CGFloat = 72
        let scale: CGFloat = 4
        let rect = CGRect(x: 0, y: 0, width: 96, height: band * CGFloat(sizes.count))
        let date = Date()
        let strokes = sizes.enumerated().map { row, size -> PKStroke in
            let y = (CGFloat(row) + 0.5) * band
            let points = (0...20).map { i in
                PKStrokePoint(location: CGPoint(x: 8 + CGFloat(i) * 4, y: y),
                              timeOffset: Double(i) * 0.01, size: CGSize(width: size, height: size),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: PKInk(type, color: .black),
                            path: PKStrokePath(controlPoints: points, creationDate: date),
                            transform: .identity, mask: nil)
        }
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = PKDrawing(strokes: strokes).image(from: rect, scale: scale)
        }
        var measured: [CGFloat] = []
        if let cg = image.cgImage, cg.width >= 9, cg.height >= sizes.count {
            let w = cg.width, h = cg.height
            let yScale = CGFloat(h) / rect.height
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            measured = pixels.withUnsafeMutableBytes { raw -> [CGFloat] in
                guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                                              bitsPerComponent: 8, bytesPerRow: w * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
                context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                let bytes = raw.bindMemory(to: UInt8.self)
                return sizes.indices.map { row in
                    let lo = Int(CGFloat(row) * band * yScale)
                    let hi = min(h, Int(CGFloat(row + 1) * band * yScale))
                    var coverage: CGFloat = 0
                    for y in lo..<hi {
                        for x in (w / 2 - 4)...(w / 2 + 4) {
                            coverage += CGFloat(bytes[(y * w + x) * 4 + 3]) / 255
                        }
                    }
                    return coverage / (9 * yScale)
                }
            }
        }
        // Le bitmap peut être orienté différemment suivant le contexte.
        // Une ligne large doit être plus couvrante que la première ligne fine.
        if let first = measured.first, let last = measured.last, first > last {
            measured.reverse()
        }
        let result = GPenTMath.WidthCalibration(samples: zip(sizes, measured).map { (size: $0.0, optical: $0.1) })
        cache[key] = result
        return result.isUsable ? result : nil
    }
}

/// Un seul stylet ou doigt suivi. Un deuxième doigt annule un tracé au doigt
/// pour laisser le zoom agir ; les doigts ne parasitent pas le stylet.
final class GPenTGesture: UIGestureRecognizer {
    var begin: ((UITouch, UIEvent) -> Bool)?
    var move: ((UITouch, UIEvent) -> Void)?
    var end: ((UITouch, UIEvent) -> Void)?
    var cancel: (() -> Void)?
    private var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let tracked {
            if tracked.type != .pencil {
                cancel?()
                self.tracked = nil
                state = .cancelled
            }
            return
        }
        guard let t = touches.first(where: { $0.type == .pencil }) ?? (touches.count == 1 ? touches.first : nil),
              begin?(t, event) == true else { state = .failed; return }
        tracked = t
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        move?(t, event)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        end?(t, event)
        tracked = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        cancel?()
        tracked = nil
        state = .cancelled
    }

    override func reset() {
        if tracked != nil { cancel?() }
        tracked = nil
        super.reset()
    }
}
