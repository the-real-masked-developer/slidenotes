import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import QuartzCore

/// GPen T : capture et aperçu indépendants. PencilKit n'est utilisé qu'à la
/// validation du trait, pour préserver le format de stockage et les outils existants.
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
    private var chunkStart = 0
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

    /// Une mesure réelle de recul suffit : aucun point ancien n'est recalculé.
    private func settleAvailable() {
        guard let c = config, let target else { return }
        while settledIndex + 1 < real.count {
            let i = settledIndex, s = real[i]
            let a = real[max(i - 1, 0)].point, b = real[i + 1].point
            let p = i == 0 ? s.point : GPenTMath.center(a, s.point, b, amount: c.smoothing, zoom: target.zoom)
            pressureEstimate = i == 0 ? s.pressure : pressureEstimate * 0.45 + s.pressure * 0.55
            settled.append(makeDot(s, at: p, a: a, b: b, pressure: pressureEstimate))
            settledIndex += 1
        }
    }

    private func tail(_ predicted: [Sample]) -> [Dot] {
        guard let last = real.last else { return [] }
        var result: [Dot] = []
        var previous = real.count > 1 ? real[real.count - 2].point : last.point
        var f = pressureEstimate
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

    /// Union de disques et de raccords tangents dans un même path rempli : pas de
    /// surimpression aux points d'échantillonnage, bords arrondis, largeur variable.
    private func addDisk(_ dot: Dot, to path: CGMutablePath, zoom: CGFloat) {
        let r = max(0.01, dot.width * zoom / 2)
        let p = CGPoint(x: dot.point.x * zoom, y: dot.point.y * zoom)
        path.move(to: CGPoint(x: p.x + r, y: p.y))
        path.addArc(center: p, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        path.closeSubpath()
    }

    private func addLink(_ a: Dot, _ b: Dot, to path: CGMutablePath, zoom: CGFloat) {
        let x = a.point.x * zoom, y = a.point.y * zoom
        let u = b.point.x * zoom, v = b.point.y * zoom
        let dx = u - x, dy = v - y, d = hypot(dx, dy)
        if d > 0.0001 {
            let ax = -dy / d * a.width * zoom / 2, ay = dx / d * a.width * zoom / 2
            let bx = -dy / d * b.width * zoom / 2, by = dx / d * b.width * zoom / 2
            path.move(to: CGPoint(x: x - ax, y: y - ay))
            path.addLine(to: CGPoint(x: u - bx, y: v - by))
            path.addLine(to: CGPoint(x: u + bx, y: v + by))
            path.addLine(to: CGPoint(x: x + ax, y: y + ay))
            path.closeSubpath()
        }
        addDisk(b, to: path, zoom: zoom)
    }

    private func outline(_ dots: [Dot]) -> CGPath {
        let p = CGMutablePath()
        guard let first = dots.first, let z = target?.zoom else { return p }
        addDisk(first, to: p, zoom: z)
        for (a, b) in zip(dots, dots.dropFirst()) { addLink(a, b, to: p, zoom: z) }
        return p
    }

    private func clearChunks() {
        for layer in chunkLayers { layer.removeFromSuperlayer() }
        chunkLayers.removeAll(keepingCapacity: true)
        chunkStart = 0
    }

    private func show(_ predicted: [Sample]) {
        guard let c = config, let target, let activeLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let shape = adjustedShape {
            clearChunks()
            if c.nib == .marker {
                activeLayer.path = GPenMarkerRenderer.roundPath(shape.map { CGPoint(x: $0.x * target.zoom, y: $0.y * target.zoom) }, width: c.width * target.zoom)
            } else { activeLayer.path = outline(shapeDots(shape)) }
            return
        }
        if c.straight, let first = real.first, let last = predicted.last ?? real.last {
            clearChunks()
            if c.nib == .marker {
                activeLayer.path = GPenMarkerRenderer.roundPath([first.point, last.point].map { CGPoint(x: $0.x * target.zoom, y: $0.y * target.zoom) }, width: c.width * target.zoom)
            } else { activeLayer.path = outline(shapeDots([first.point, last.point])) }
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
        // Les anciens morceaux opaques restent immobiles. Seule la fin est retracée.
        if settled.count - chunkStart >= 64 {
            let chunk = makeLayer()
            chunk.path = outline(Array(settled[chunkStart..<settled.count]))
            chunkLayers.append(chunk)
            chunkStart = settled.count - 1
        }
        activeLayer.path = outline(Array(settled.dropFirst(chunkStart)) + live)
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
        activeLayer = makeLayer()
        if c.nib == .marker { markerTracker = MarkerPassTracker(width: c.width) }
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
        for co in event.coalescedTouches(for: t) ?? [t] { if let s = sample(co) { append(s) } }
        if let s = sample(t) { append(s) }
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
        let ratio = InkCalibration.ratio(c.inkType)
        let points = list.map { d in
            PKStrokePoint(location: d.point, timeOffset: max(0, d.time - firstTime),
                          size: CGSize(width: d.width / ratio, height: d.width / ratio),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(c.inkType, color: c.color),
                        path: PKStrokePath(controlPoints: points, creationDate: creationDate), transform: .identity, mask: nil)
    }

    private func end(_ t: UITouch, _ event: UIEvent) {
        guard let dest = target, let c = config else { cancel(); return }
        holdTimer?.invalidate()
        holdTimer = nil
        if snapped == nil {
            for co in event.coalescedTouches(for: t) ?? [t] { if let s = sample(co) { append(s) } }
            if let s = sample(t) { append(s) }
        }
        let dots: [Dot]
        if let adjustedShape { dots = shapeDots(adjustedShape) }
        else if c.straight, let a = real.first, let b = real.last { dots = shapeDots([a.point, b.point]) }
        else { dots = settled + tail([]) }
        let shape = snapped != nil
        show([])
        let layers = chunkLayers + (activeLayer.map { [$0] } ?? [])
        let final = stroke(dots)
        // Le rendu final est confié à la page une seule fois.
        config = nil
        chunkLayers = []
        activeLayer = nil
        target = nil
        real.removeAll(keepingCapacity: true)
        settled.removeAll(keepingCapacity: true)
        if let final { onFinish?(final, dest.ink, shape) }
        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layers.forEach { $0.removeFromSuperlayer() }
            CATransaction.commit()
        }
    }

    private func cancel() {
        holdTimer?.invalidate()
        holdTimer = nil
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
