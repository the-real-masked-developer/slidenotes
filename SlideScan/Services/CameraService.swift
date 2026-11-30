import AVFoundation
import UIKit
import Vision

final class CameraService: NSObject, ObservableObject {
    @Published var authorized: Bool?
    @Published var livePoints: [CGPoint]?          // coins détectés, en coordonnées de l'aperçu
    @Published var stability: Double = 0           // 0...1, pour la capture auto
    @Published var isCapturing = false
    @Published var zoom: CGFloat = 1               // facteur affiché (1× = objectif grand-angle)
    @Published var autoCapture = false

    var onPhoto: ((Data) -> Void)?
    var detectionPaused = false

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "slidescan.session")
    private let videoQueue = DispatchQueue(label: "slidescan.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    private var wideFactor: CGFloat = 1

    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?

    private var lastDetection: CFTimeInterval = 0
    private var lastQuad: Quad?
    private var smoothed: [CGPoint]?
    private var stableCount = 0
    private var missCount = 0
    private var lastExposureUpdate: CFTimeInterval = 0
    private var lastAutoShot: CFTimeInterval = 0
    private let stableFramesNeeded = 10

    // MARK: Cycle de vie

    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        setupRotationIfPossible()
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorized = true
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { self.authorized = ok }
                if ok { self.run() }
            }
        default:
            authorized = false
        }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func run() {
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
        layer.connection?.videoRotationAngle = coordinator.videoRotationAngleForHorizonLevelPreview
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] c, _ in
            DispatchQueue.main.async {
                self?.previewLayer?.connection?.videoRotationAngle = c.videoRotationAngleForHorizonLevelPreview
            }
        }
    }

    // MARK: Actions

    func capture() {
        guard !isCapturing, configured else { return }
        isCapturing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // Orientation physique du téléphone (fonctionne même si l'interface est bloquée en portrait).
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        sessionQueue.async {
            if let conn = self.photoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
            let settings = AVCapturePhotoSettings()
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

    private func handleLive(_ quad: Quad?) {
        guard !detectionPaused, let layer = previewLayer else { return }
        guard let quad else {
            missCount += 1
            if missCount > 4 { livePoints = nil; smoothed = nil; lastQuad = nil; stableCount = 0; stability = 0 }
            return
        }
        missCount = 0

        if let last = lastQuad, quad.maxDistance(to: last) < 0.015 { stableCount += 1 } else { stableCount = 0 }
        lastQuad = quad
        stability = min(1, Double(stableCount) / Double(stableFramesNeeded))

        let pts = quad.points.map { layer.layerPointConverted(fromCaptureDevicePoint: $0) }
        if let prev = smoothed, prev.count == 4 {
            smoothed = zip(prev, pts).map { CGPoint(x: $0.x * 0.45 + $1.x * 0.55, y: $0.y * 0.45 + $1.y * 0.55) }
        } else {
            smoothed = pts
        }
        livePoints = smoothed

        let now = CACurrentMediaTime()
        // Mesure de l'exposition sur la diapo elle-même → texte bien lisible.
        if now - lastExposureUpdate > 1.0 {
            lastExposureUpdate = now
            setPointOfInterest(quad.center, focus: false)
        }
        if autoCapture, stableCount >= stableFramesNeeded, !isCapturing, now - lastAutoShot > 2.5 {
            lastAutoShot = now
            stableCount = 0
            capture()
        }
    }
}

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !detectionPaused else { return }
        let now = CACurrentMediaTime()
        guard now - lastDetection > 0.08, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastDetection = now
        let quad = QuadDetector.detectLive(in: buffer)
        DispatchQueue.main.async { self.handleLive(quad) }
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        DispatchQueue.main.async {
            self.isCapturing = false
            if let data { self.onPhoto?(data) }
        }
    }
}
