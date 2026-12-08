import AVFoundation
import UIKit
import Vision
import CoreMotion

final class CameraService: NSObject, ObservableObject {
    @Published var authorized: Bool?
    @Published var livePoints: [CGPoint]?          // coins détectés, en coordonnées de l'aperçu
    @Published var stability: Double = 0           // 0...1, pour la capture auto
    @Published var isCapturing = false
    @Published var zoom: CGFloat = 1               // facteur affiché (1× = objectif grand-angle)
    @Published var autoCapture = false

    var onPhoto: ((Data) -> Void)?
    var detectionPaused = false
    /// Mode cours : capture chaque NOUVELLE diapo toute seule (une diapo déjà prise n'est pas reprise),
    /// avec des analyses espacées pour économiser la batterie.
    var continuous = false
    private let sigLock = NSLock()
    private var slideBox: CGRect?                // zone de la diapo suivie (repère du capteur), lue par l'analyse vidéo
    private var currentSignature: [UInt8]?       // empreinte de la diapo visée (dernière analyse)
    private var shotSignature: [UInt8]?          // empreinte de la dernière diapo prise

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "sidenotes.session")
    private let videoQueue = DispatchQueue(label: "sidenotes.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    // Les entrées de cycle de vie et le résultat photo sont traités sur le fil principal.
    private var wantsSession = false
    private var sessionGeneration: UInt64 = 0
    private var activePhotoID: Int64?
    // Une diapo n'est reconnue comme prise qu'après remise d'une photo valide.
    private var pendingShotSignature: [UInt8]?
    private var wideFactor: CGFloat = 1

    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?

    private var lastDetection: CFTimeInterval = 0
    private var lastExposureUpdate: CFTimeInterval = 0
    private var lastAutoShot: CFTimeInterval = 0

    // Suivi de la diapo (logique calée par simulation sur une détection bruitée).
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
        guard previewLayer !== layer else { return }
        // Un nouvel aperçu (réouverture/reconstruction réelle) nécessite
        // son propre coordinateur et ne doit pas recevoir les anciens callbacks.
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotationCoordinator = nil
        previewLayer = layer
        setupRotationIfPossible()
    }

    func detach(_ layer: AVCaptureVideoPreviewLayer) {
        guard previewLayer === layer else { return }
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotationCoordinator = nil
        previewLayer = nil
    }

    func start() {
        guard !wantsSession else { return }
        wantsSession = true
        detectionPaused = false
        resetTracking()
        sigLock.lock(); currentSignature = nil; slideBox = nil; sigLock.unlock()
        sessionGeneration &+= 1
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
        activePhotoID = nil
        pendingShotSignature = nil
        isCapturing = false
        motion.stopGyroUpdates()
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    /// Le téléphone tourne-t-il (main qui bouge, on vise) ? Pas de capture automatique pendant ce temps.
    private var phoneMoving: Bool {
        guard let r = motion.gyroData?.rotationRate else { return false }
        return (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot() > 0.35
    }

    private func run() {
        if motion.isGyroAvailable, !motion.isGyroActive {
            motion.gyroUpdateInterval = 1.0 / 30
            motion.startGyroUpdates()
        }
        sessionQueue.async {
            if !self.configured { self.configure() }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        // Caméra virtuelle multi-objectifs : bascule seule vers le téléobjectif quand on zoome.
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
            mediaType: .video, position: .back)
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        self.device = device
        session.addInput(input)

        if device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera {
            wideFactor = device.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1
        }

        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            device.isSubjectAreaChangeMonitoringEnabled = true
            // Écran de projection lumineux dans une salle sombre : on sous-expose légèrement.
            device.setExposureTargetBias(-0.3, completionHandler: nil)
            device.videoZoomFactor = wideFactor
            device.unlockForConfiguration()
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
            let dims = device.activeFormat.supportedMaxPhotoDimensions
                .filter { Int($0.width) * Int($0.height) <= 13_000_000 }
            if let best = dims.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
                photoOutput.maxPhotoDimensions = best
            }
        }

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        session.commitConfiguration()
        configured = true
        DispatchQueue.main.async { self.setupRotationIfPossible() }
    }

    private func setupRotationIfPossible() {
        guard rotationCoordinator == nil, let device, let layer = previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        applyPreviewRotation(coordinator, layer: layer)
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self, weak layer] c, _ in
            DispatchQueue.main.async {
                guard let self, let layer else { return }
                self.applyPreviewRotation(c, layer: layer)
            }
        }
    }

    private func applyPreviewRotation(_ coordinator: AVCaptureDevice.RotationCoordinator, layer: AVCaptureVideoPreviewLayer) {
        guard rotationCoordinator === coordinator, previewLayer === layer,
              let connection = layer.connection else { return }
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        guard connection.videoRotationAngle != angle, connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    // MARK: Actions

    func capture() {
        guard wantsSession, !isCapturing, configured else { return }
        let settings = AVCapturePhotoSettings()
        let id = settings.uniqueID
        activePhotoID = id
        if continuous {
            sigLock.lock(); pendingShotSignature = currentSignature; sigLock.unlock()
        } else { pendingShotSignature = nil }
        isCapturing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // Orientation physique du téléphone (fonctionne même si l'interface est bloquée en portrait).
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        sessionQueue.async {
            guard self.session.isRunning, let connection = self.photoOutput.connection(with: .video), connection.isActive else {
                DispatchQueue.main.async { self.completeCapture(id: id, data: nil) }
                return
            }
            if let conn = self.photoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            settings.photoQualityPrioritization = .balanced
            // Flash : désactivé par défaut (il se reflète sur l'écran de projection).
            let raw = UserDefaults.standard.integer(forKey: SettingsKeys.flashMode)
            let mode = AVCaptureDevice.FlashMode(rawValue: raw) ?? .off
            settings.flashMode = self.photoOutput.supportedFlashModes.contains(mode) ? mode : .off
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func setZoom(_ display: CGFloat) {
        guard let device else { return }
        let target = display * wideFactor
        let maxZ = min(device.maxAvailableVideoZoomFactor, wideFactor * 15)
        let clamped = max(device.minAvailableVideoZoomFactor, min(target, maxZ))
        sessionQueue.async {
            guard (try? device.lockForConfiguration()) != nil else { return }
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
        }
        zoom = clamped / wideFactor
    }

    func focus(at layerPoint: CGPoint) {
        guard let layer = previewLayer else { return }
        let p = layer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        setPointOfInterest(p, focus: true)
        // Le point touché indique aussi la diapo voulue : on suit le rectangle qui le contient (pendant 8 s).
        target = p
        targetUntil = CACurrentMediaTime() + 8
        tracked = nil
        stableSince = nil
    }

    private func setPointOfInterest(_ p: CGPoint, focus: Bool) {
        guard let device else { return }
        sessionQueue.async {
            guard (try? device.lockForConfiguration()) != nil else { return }
            if focus, device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = p
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = p
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        }
    }

    // MARK: Détection live

    private func resetTracking() {
        tracked = nil; stableSince = nil; stability = 0; livePoints = nil
    }

    private func handleLive(_ candidates: [Quad]) {
        guard wantsSession, !detectionPaused, let layer = previewLayer else { return }
        let now = CACurrentMediaTime()
        guard !candidates.isEmpty else {
            // Quelques images sans détection ne remettent pas tout à zéro (reflets, quelqu'un qui passe).
            if now - lastSeen > Self.dropout { resetTracking() }
            return
        }
        lastSeen = now

        // On garde la diapo déjà suivie si elle est encore là ; sinon, le meilleur candidat.
        // Si l'utilisateur a touché l'écran : le rectangle qui contient ce point passe avant tout.
        var quad = candidates[0]
        if let p = target, now < targetUntil, let hit = candidates.first(where: { $0.contains(p) }) {
            quad = hit
            if let t = tracked, !t.contains(p) { tracked = nil; stableSince = nil }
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
            } else if deviation > Self.moved || moving {
                stableSince = nil                                    // entre les deux : on garde le chrono
            }
        } else {
            tracked = quad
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
        if continuous {
            let xs = shown.points.map(\.x), ys = shown.points.map(\.y)
            let box = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 1) - (xs.min() ?? 0),
                             height: (ys.max() ?? 1) - (ys.min() ?? 0))
            sigLock.lock(); slideBox = box; sigLock.unlock()
        }
        if autoCapture, stability >= 1, !isCapturing, now - lastAutoShot > 2.5 {
            if continuous {
                // Mode cours : seulement si la diapo a changé depuis la dernière prise.
                sigLock.lock()
                let current = currentSignature, previous = shotSignature
                sigLock.unlock()
                guard let current else { return }
                if let previous, !SlideChange.differs(current, previous) {
                    lastAutoShot = now                  // même diapo : on revérifie un peu plus tard
                    return
                }
            }
            lastAutoShot = now
            stableSince = nil
            stability = 0
            capture()
        }
    }
}

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !detectionPaused else { return }
        let now = CACurrentMediaTime()
        // ≈ 15 analyses/s ; 8/s en mode Économie d'énergie ; 4/s en mode cours (la caméra tourne longtemps).
        let interval = continuous ? 0.25 : (ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.125 : 0.066)
        guard now - lastDetection > interval, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastDetection = now
        if continuous {
            sigLock.lock(); let box = slideBox; sigLock.unlock()
            if let box, let sig = Self.signature(buffer, box: box) {
                sigLock.lock(); currentSignature = sig; sigLock.unlock()
            }
        }
        let candidates = QuadDetector.detectLiveCandidates(in: buffer)
        DispatchQueue.main.async { self.handleLive(candidates) }
    }
}

extension CameraService {
    /// Empreinte de la diapo : luminosité moyenne de 24 × 16 cases dans sa zone (plan de luminance de l'image).
    static func signature(_ buffer: CVPixelBuffer, box: CGRect) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard w > 8, h > 8 else { return nil }
        let px = base.assumingMemoryBound(to: UInt8.self)
        let x0 = max(0, min(w - 2, Int(box.minX * CGFloat(w)))), x1 = max(x0 + 1, min(w - 1, Int(box.maxX * CGFloat(w))))
        let y0 = max(0, min(h - 2, Int(box.minY * CGFloat(h)))), y1 = max(y0 + 1, min(h - 1, Int(box.maxY * CGFloat(h))))
        let gx = 24, gy = 16
        var out = [UInt8](repeating: 0, count: gx * gy)
        for j in 0..<gy {
            for i in 0..<gx {
                let cx = x0 + (2 * i + 1) * (x1 - x0) / (2 * gx)
                let cy = y0 + (2 * j + 1) * (y1 - y0) / (2 * gy)
                var sum = 0, n = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        let x = min(max(cx + dx * 2, 0), w - 1), y = min(max(cy + dy * 2, 0), h - 1)
                        sum += Int(px[y * row + x]); n += 1
                    }
                }
                out[j * gx + i] = UInt8(sum / n)
            }
        }
        return out
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let id = photo.resolvedSettings.uniqueID
        DispatchQueue.main.async { self.completeCapture(id: id, data: data) }
    }

    private func completeCapture(id: Int64, data: Data?) {
        guard wantsSession, activePhotoID == id else { return }
        activePhotoID = nil
        // Le résultat est remis avant le signal de fin, pour que Terminer
        // ne ferme pas une session dont la dernière photo n'est pas encore remise.
        if let data {
            if let signature = pendingShotSignature {
                sigLock.lock(); shotSignature = signature; sigLock.unlock()
            }
            onPhoto?(data)
        }
        pendingShotSignature = nil
        isCapturing = false
    }
}
