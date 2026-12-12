import AVFoundation
import UIKit
import Vision
import CoreMotion

@MainActor
final class CameraService: NSObject, ObservableObject {
    @Published var authorized: Bool?
    @Published var livePoints: [CGPoint]?          // coins détectés, en coordonnées de l'aperçu
    @Published var stability: Double = 0           // 0...1, pour la capture auto
    @Published var isCapturing = false
    @Published var zoom: CGFloat = 1               // facteur affiché (1× = objectif grand-angle)
    @Published var autoCapture = false {
        didSet {
            if oldValue != autoCapture { stableSince = nil; stability = 0; automaticProgress = 0; changeConfirmation.reset() }
        }
    }
    @Published private(set) var automaticProgress: Double = 0
    @Published private(set) var isZooming = false
    private var pinchActive = false
    private var zoomInFlight = false
    private var desiredZoom: CGFloat?

    var onPhoto: ((Data) -> Void)?
    var detectionPaused = false {
        didSet {
            if detectionPaused && !oldValue { resetTracking() }
            updateAnalysis()
        }
    }
    /// Mode cours : capture chaque NOUVELLE diapo toute seule (une diapo déjà prise n'est pas reprise),
    /// avec des analyses espacées pour économiser la batterie.
    var continuous = false { didSet { updateAnalysis() } }
    var courseFrequency = 0
    private var shotSignature: [UInt8]?
    private var observedSignature: [UInt8]?
    private var changeConfirmation = SlideChange.Confirmation()
    private lazy var pipeline: CameraCapturePipeline = CameraCapturePipeline(
        onReady: { [weak self] generation, limits in
            guard let self, self.wantsSession, self.sessionGeneration == generation else { return }
            self.zoomLimits = limits
            if let limits { self.zoom = limits.clamp(limits.current) }
            self.setupRotationIfPossible()
        },
        onFrame: { [weak self] generation, epoch, candidates, signature in
            guard let self, self.pipeline.accepts(generation: generation, epoch: epoch) else { return }
            self.handleLive(candidates, signature: signature)
        },
        onPhoto: { [weak self] request, data in self?.completeCapture(id: request, data: data) }
    )
    var session: AVCaptureSession { pipeline.session }
    @Published private var zoomLimits: CameraCapturePipeline.ZoomLimits?
    var lensStops: [CGFloat] { zoomLimits?.lensStops ?? [] }
    var canZoom: Bool { wantsSession && zoomLimits != nil && !isCapturing }
    private func updateAnalysis() {
        pipeline.setAnalysis(generation: sessionGeneration,
                             paused: detectionPaused || isZooming || !wantsSession, continuous: continuous)
    }
    // Les entrées de cycle de vie et le résultat photo sont traités sur le fil principal.
    private var wantsSession = false
    private var sessionGeneration: UInt64 = 0
    private var activePhotoID: UUID?
    // Une diapo n'est reconnue comme prise qu'après remise d'une photo valide.
    private var pendingShotSignature: [UInt8]?

    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    // Seule la génération Sendable traverse le callback KVO.
    private var rotationGeneration = UUID()

    private var lastExposureUpdate: CFTimeInterval = 0
    private var lastAutoShot: CFTimeInterval = 0

    // Suivi de la diapo (logique calée par simulation sur une détection bruitée).
    private var courseAnchor: Quad?
    private var tracked: Quad?                       // position moyenne de la diapo suivie
    private var target: CGPoint?                     // point touché par l'utilisateur (repère capteur)
    private var targetUntil: CFTimeInterval = 0
    private var stableSince: CFTimeInterval?         // début de la période immobile
    private var lastSeen: CFTimeInterval = 0
    private let motion = CMMotionManager()
    /// Temps pendant lequel la diapo doit rester immobile avant la capture automatique.
    static let stableDuration: CFTimeInterval = 0.9
    private static let sameSlide: CGFloat = 0.12      // au-delà : c'est un autre rectangle
    private static let still: CGFloat = 0.03          // tremblement toléré (part de l'image)
    private static let moved: CGFloat = 0.06          // au-delà : la diapo a vraiment bougé
    private static let dropout: CFTimeInterval = 0.35 // détection perdue tolérée

    // MARK: Cycle de vie

    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        if previewLayer !== layer {
            invalidateRotation()
            previewLayer = layer
        }
        setupRotationIfPossible()
    }

    func detach(_ layer: AVCaptureVideoPreviewLayer) {
        guard previewLayer === layer else { return }
        invalidateRotation()
        previewLayer = nil
    }

    private func invalidateRotation() {
        rotationGeneration = UUID()
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotationCoordinator = nil
    }

    func start() {
        guard !wantsSession else { return }
        wantsSession = true
        sessionGeneration &+= 1
        detectionPaused = false
        resetTracking()
        updateAnalysis()
        let generation = sessionGeneration
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorized = true
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    guard self.wantsSession, self.sessionGeneration == generation else { return }
                    self.authorized = ok
                    if ok { self.run() }
                }
            }
        default:
            authorized = false
        }
    }

    func stop() {
        wantsSession = false
        sessionGeneration &+= 1
        detectionPaused = true
        pinchActive = false
        zoomInFlight = false
        desiredZoom = nil
        isZooming = false
        resetTracking()
        activePhotoID = nil
        pendingShotSignature = nil
        zoomLimits = nil
        isCapturing = false
        motion.stopGyroUpdates()
        pipeline.stop()
    }

    /// Le téléphone tourne-t-il (main qui bouge, on vise) ? Pas de capture automatique pendant ce temps.
    private var phoneMoving: Bool {
        guard let r = motion.gyroData?.rotationRate else { return false }
        return (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot() > 0.35
    }

    private func run() {
        if motion.isGyroAvailable, !motion.isGyroActive {
            motion.gyroUpdateInterval = continuous ? 0.1 : 1.0 / 30
            motion.startGyroUpdates()
        }
        pipeline.start(generation: sessionGeneration)
    }

    private func setupRotationIfPossible() {
        guard rotationCoordinator == nil, zoomLimits != nil, let layer = previewLayer,
              let device = session.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).first else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        let generation = rotationGeneration
        applyPreviewRotation(coordinator.videoRotationAngleForHorizonLevelPreview, generation: generation)
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelPreview
            Task { @MainActor [weak self] in
                self?.applyPreviewRotation(angle, generation: generation)
            }
        }
    }

    private func applyPreviewRotation(_ angle: CGFloat, generation: UUID) {
        guard rotationGeneration == generation, rotationCoordinator != nil,
              let connection = previewLayer?.connection,
              connection.videoRotationAngle != angle,
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    // MARK: Actions

    func capture() {
        guard wantsSession, !isCapturing, !isZooming, zoomLimits != nil else { return }
        stableSince = nil
        stability = 0
        automaticProgress = 0
        let id = UUID()
        activePhotoID = id
        pendingShotSignature = continuous ? observedSignature : nil
        changeConfirmation.reset()
        isCapturing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        pipeline.capture(request: id, angle: angle,
                         flashRaw: continuous ? AVCaptureDevice.FlashMode.off.rawValue : UserDefaults.standard.integer(forKey: SettingsKeys.flashMode),
                         courseFrequency: continuous ? courseFrequency : nil)
    }

    func beginZoomInteraction() {
        guard canZoom else { return }
        pinchActive = true
        suspendForZoom()
    }

    func endZoomInteraction() {
        pinchActive = false
        finishZoomIfIdle()
    }

    private func suspendForZoom() {
        guard !isZooming else { return }
        isZooming = true
        resetTracking()
        target = nil
        targetUntil = 0
        updateAnalysis()
    }

    private func finishZoomIfIdle() {
        guard isZooming, !pinchActive, !zoomInFlight, desiredZoom == nil else { return }
        isZooming = false
        resetTracking()
        updateAnalysis()
    }

    func setZoom(_ display: CGFloat) {
        guard canZoom, let zoomLimits, display.isFinite else { return }
        let next = zoomLimits.clamp(display)
        guard abs(next - zoom) > 0.001 else { return }
        suspendForZoom()
        zoom = next
        desiredZoom = next
        submitZoomIfNeeded()
    }

    // Une seule mutation device en vol ; le pincement remplace la demande
    // en attente plutôt que d'empiler des locks AVFoundation par frame.
    private func submitZoomIfNeeded() {
        guard !zoomInFlight, let requested = desiredZoom else { finishZoomIfIdle(); return }
        desiredZoom = nil
        zoomInFlight = true
        let generation = sessionGeneration
        pipeline.setZoom(requested, generation: generation) { [weak self] actual in
            guard let self, self.wantsSession, self.sessionGeneration == generation else { return }
            self.zoomInFlight = false
            if self.desiredZoom == nil, let actual { self.zoom = actual }
            self.submitZoomIfNeeded()
        }
    }

    func focus(at layerPoint: CGPoint) {
        guard let layer = previewLayer else { return }
        let p = layer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        setPointOfInterest(p, focus: true)
        // Le point touché indique aussi la diapo voulue : on suit le rectangle qui le contient (pendant 8 s).
        target = p
        targetUntil = continuous ? .infinity : CACurrentMediaTime() + 8
        resetTracking()
    }

    private func setPointOfInterest(_ p: CGPoint, focus: Bool) {
        pipeline.setPointOfInterest(p, focus: focus)
    }

    // MARK: Détection live

    private func resetTracking() {
        courseAnchor = nil
        tracked = nil; stableSince = nil; stability = 0; automaticProgress = 0; livePoints = nil
        observedSignature = nil
        changeConfirmation.reset()
        pipeline.setQuad(nil)
    }

    private func handleLive(_ candidates: [Quad], signature: [UInt8]?) {
        guard wantsSession, !detectionPaused, !isZooming, zoomLimits != nil, let layer = previewLayer else { return }
        let now = CACurrentMediaTime()
        if continuous {
            handleCourse(candidates, signature: signature, layer: layer, now: now)
            return
        }
        guard !candidates.isEmpty else {
            // Quelques images sans détection ne remettent pas tout à zéro (reflets, quelqu'un qui passe).
            if continuous || now - lastSeen > Self.dropout { resetTracking() }
            return
        }
        lastSeen = now

        // On garde la diapo déjà suivie si elle est encore là ; sinon, le meilleur candidat.
        // Si l'utilisateur a touché l'écran : le rectangle qui contient ce point passe avant tout.
        var quad = candidates[0]
        if let p = target, now < targetUntil, let hit = candidates.first(where: { $0.contains(p) }) {
            quad = hit
            if let t = tracked, !t.contains(p) { resetTracking() }
        }
        if let t = tracked, (target == nil || now >= targetUntil),
           let near = candidates.min(by: { $0.maxDistance(to: t) < $1.maxDistance(to: t) }),
           near.maxDistance(to: t) < Self.sameSlide {
            quad = near
        }

        if let t = tracked, quad.maxDistance(to: t) < Self.sameSlide {
            let deviation = quad.maxDistance(to: t)
            tracked = t.blended(toward: quad, amount: 0.35)          // moyenne glissante : contour posé
            let moving = phoneMoving
            if deviation < Self.still && !moving {
                if stableSince == nil { stableSince = now }
            } else if continuous || deviation > Self.moved || moving {
                changeConfirmation.reset()
                stableSince = nil                                    // entre les deux : on garde le chrono
            }
        } else {
            tracked = quad
            changeConfirmation.reset()
            stableSince = nil
        }
        stability = stableSince.map { min(1, (now - $0) / Self.stableDuration) } ?? 0

        guard let shown = tracked else { return }
        livePoints = shown.points.map { layer.layerPointConverted(fromCaptureDevicePoint: $0) }

        // Mesure de l'exposition sur la diapo elle-même → texte bien lisible.
        if now - lastExposureUpdate > 1.0 {
            lastExposureUpdate = now
            setPointOfInterest(shown.center, focus: false)
        }

        // La caméra ponctuelle conserve sa cadence et son comportement.
        let ready = autoCapture && !isCapturing && now - lastAutoShot > 2.5
        automaticProgress = ready ? stability : 0
        if ready, stability >= 1 {
            lastAutoShot = now
            capture()
        }
    }

    private func handleCourse(_ candidates: [Quad], signature: [UInt8]?,
                              layer: AVCaptureVideoPreviewLayer, now: CFTimeInterval) {
        if phoneMoving {
            target = nil
            resetTracking()
            return
        }
        let selected: Quad?
        if let anchor = courseAnchor {
            selected = candidates.filter { CourseTargetGeometry.matches($0.points, anchor: anchor.points) }
                .min(by: { $0.maxDistance(to: anchor) < $1.maxDistance(to: anchor) })
        } else if let target {
            selected = candidates.first(where: { $0.contains(target) })
        } else {
            selected = candidates.first
        }
        guard let selected else {
            // Ne jamais sauter sur le décor lors d'une occultation.
            stableSince = nil; stability = 0; automaticProgress = 0
            observedSignature = nil; changeConfirmation.reset(); livePoints = nil
            return
        }
        if courseAnchor == nil {
            courseAnchor = selected
            target = nil
            lastExposureUpdate = now
            setPointOfInterest(selected.center, focus: false)
        }
        let anchor = courseAnchor ?? selected
        pipeline.setQuad(anchor)
        livePoints = anchor.points.map { layer.layerPointConverted(fromCaptureDevicePoint: $0) }
        if stableSince == nil { stableSince = now }
        stability = stableSince.map { min(1, (now - $0) / Self.stableDuration) } ?? 0
        observedSignature = signature
        guard autoCapture, !isCapturing else {
            changeConfirmation.reset(); automaticProgress = 0
            return
        }
        let confirmed = changeConfirmation.observe(signature, lastShot: shotSignature)
        automaticProgress = confirmed ? stability : 0
        if confirmed, stability >= 1 { capture() }
    }

    private func completeCapture(id: UUID, data: Data?) {
        guard wantsSession, activePhotoID == id else { return }
        activePhotoID = nil
        // Le résultat est remis avant le signal de fin, pour que Terminer
        // ne ferme pas une session dont la dernière photo n'est pas encore remise.
        if let data {
            if let signature = pendingShotSignature {
                shotSignature = signature
            }
            onPhoto?(data)
        }
        pendingShotSignature = nil
        isCapturing = false
    }
}
