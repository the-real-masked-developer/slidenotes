import AVFoundation
import UIKit
import CoreMotion
import os

/// Frontière AVFoundation : les objets Objective-C de capture ne sont pas
/// Sendable. La conformité contrôlée manuellement ne concerne QUE ce propriétaire,
/// jamais CameraService, le modèle, ou les objets UI.
/// Invariants : toutes les mutations session/device/outputs et la table des
/// photos appartiennent à sessionQueue ; lastDetection à videoQueue ;
/// état d'analyse sous verrou. Les callbacks ne transportent que des valeurs.
/// La référence session immuable est partagée avec AVCaptureVideoPreviewLayer
/// (usage documenté AVFoundation), aucune mutation de session depuis l'UI.
final class CameraCapturePipeline: NSObject, @unchecked Sendable {
    struct ZoomLimits: Sendable {
        let minimum: CGFloat
        let maximum: CGFloat
        let wide: CGFloat
        var switchFactors: [CGFloat] = []
        var current: CGFloat = 1

        func clamp(_ display: CGFloat) -> CGFloat {
            let value = display.isFinite ? display : 1
            return max(minimum, min(value * wide, maximum)) / wide
        }

        // Les seuils de la caméra virtuelle correspondent aux champs de
        // vision natifs, pas à une liste d'objectifs codée en dur.
        var lensStops: [CGFloat] {
            var result: [CGFloat] = []
            for value in ([CGFloat(1)] + switchFactors).sorted()
                where value.isFinite && value >= minimum && value <= maximum {
                let display = value / wide
                if result.last.map({ abs($0 - display) > 0.001 }) ?? true {
                    result.append(display)
                }
            }
            return result.isEmpty ? [clamp(1)] : result
        }
    }

    struct Analysis: Sendable {
        var generation: UInt64 = 0
        var epoch: UInt64 = 0
        var paused = true
        var continuous = false
        var quad: Quad?
        var signature: [UInt8]?
    }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "sidenotes.session")
    private let videoQueue = DispatchQueue(label: "sidenotes.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    private var wideFactor: CGFloat = 1
    private var photoRequests: [Int64: UUID] = [:]
    private var lastDetection: CFTimeInterval = 0
    private let analysis = OSAllocatedUnfairLock(initialState: Analysis())
    private let onReady: @MainActor @Sendable (UInt64, ZoomLimits?) -> Void
    private let onFrame: @MainActor @Sendable (UInt64, UInt64, [Quad], [UInt8]?) -> Void
    private let onPhoto: @MainActor @Sendable (UUID, Data?) -> Void

    init(onReady: @escaping @MainActor @Sendable (UInt64, ZoomLimits?) -> Void,
         onFrame: @escaping @MainActor @Sendable (UInt64, UInt64, [Quad], [UInt8]?) -> Void,
         onPhoto: @escaping @MainActor @Sendable (UUID, Data?) -> Void) {
        self.onReady = onReady
        self.onFrame = onFrame
        self.onPhoto = onPhoto
        super.init()
    }

    func setAnalysis(generation: UInt64, paused: Bool, continuous: Bool) {
        analysis.withLock { state in
            guard state.generation != generation || state.paused != paused ||
                state.continuous != continuous else { return }
            if state.generation != generation || state.continuous != continuous || state.paused != paused {
                state.quad = nil
                state.signature = nil
            }
            state.generation = generation
            state.paused = paused
            state.continuous = continuous
            state.epoch &+= 1
        }
    }

    func accepts(generation: UInt64, epoch: UInt64) -> Bool {
        analysis.withLock { !$0.paused && $0.generation == generation && $0.epoch == epoch }
    }

    func setQuad(_ quad: Quad?) { analysis.withLock { $0.quad = quad } }
    func currentSignature() -> [UInt8]? { analysis.withLock { $0.signature } }

    func start(generation: UInt64) {
        sessionQueue.async { [self] in
            dispatchPrecondition(condition: .onQueue(sessionQueue))
            guard analysis.withLock({ $0.generation == generation }) else { return }
            if !configured { configure() }
            guard analysis.withLock({ $0.generation == generation }) else { return }
            if configured, !session.isRunning { session.startRunning() }
            let limits: ZoomLimits? = session.isRunning ? device.map {
                ZoomLimits(minimum: $0.minAvailableVideoZoomFactor,
                           maximum: min($0.maxAvailableVideoZoomFactor, wideFactor * 15),
                           wide: wideFactor,
                           switchFactors: $0.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) },
                           current: $0.videoZoomFactor / wideFactor)
            } : nil
            let ready = onReady
            DispatchQueue.main.async { ready(generation, limits) }
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            photoRequests.removeAll()
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() {
        dispatchPrecondition(condition: .onQueue(sessionQueue))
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
    }


    func capture(request: UUID, angle: CGFloat, flashRaw: Int) {
        sessionQueue.async { [self] in
            guard configured, session.isRunning,
                  let connection = photoOutput.connection(with: .video), connection.isActive else {
                deliver(request, nil)
                return
            }
            let settings = AVCapturePhotoSettings()
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
            settings.photoQualityPrioritization = .balanced
            let mode = AVCaptureDevice.FlashMode(rawValue: flashRaw) ?? .off
            settings.flashMode = photoOutput.supportedFlashModes.contains(mode) ? mode : .off
            photoRequests[settings.uniqueID] = request
            photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func setZoom(_ display: CGFloat, generation: UInt64,
                 completion: @escaping @MainActor @Sendable (CGFloat?) -> Void) {
        sessionQueue.async { [self] in
            guard analysis.withLock({ $0.generation == generation }), let device else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            if (try? device.lockForConfiguration()) != nil {
                let maximum = min(device.maxAvailableVideoZoomFactor, wideFactor * 15)
                device.videoZoomFactor = max(device.minAvailableVideoZoomFactor, min(display * wideFactor, maximum))
                device.unlockForConfiguration()
            }
            let actual = device.videoZoomFactor / wideFactor
            analysis.withLock { state in
                guard state.generation == generation else { return }
                state.quad = nil
                state.signature = nil
                state.epoch &+= 1
            }
            DispatchQueue.main.async { completion(actual) }
        }
    }

    func setPointOfInterest(_ p: CGPoint, focus: Bool) {
        sessionQueue.async { [self] in
            guard let device, (try? device.lockForConfiguration()) != nil else { return }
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

    private func deliver(_ request: UUID, _ data: Data?) {
        let callback = onPhoto
        DispatchQueue.main.async { callback(request, data) }
    }
}

extension CameraCapturePipeline: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        dispatchPrecondition(condition: .onQueue(videoQueue))
        let state = analysis.withLock { $0 }
        guard !state.paused else { return }
        let now = CACurrentMediaTime()
        let interval = state.continuous ? SlideChange.analysisInterval : (ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.125 : 0.066)
        guard now - lastDetection > interval, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastDetection = now
        let candidates = QuadDetector.detectLiveCandidates(in: buffer)
        // Même image pour la géométrie et l'empreinte. La zone suivie lissée
        // évite le scintillement des contours ; aucun résultat ancien si elle disparaît.
        var signature: [UInt8]?
        if state.continuous, let quad = state.quad,
           candidates.contains(where: { $0.maxDistance(to: quad) < 0.03 }) {
            signature = Self.signature(buffer, quad: quad)
        }
        let observedSignature = signature
        analysis.withLock { current in
            if current.generation == state.generation && current.epoch == state.epoch {
                current.signature = observedSignature
            }
        }
        guard accepts(generation: state.generation, epoch: state.epoch) else { return }
        let callback = onFrame
        DispatchQueue.main.async { callback(state.generation, state.epoch, candidates, observedSignature) }
    }

    /// Échantillonnage surfacique 96 × 64, à l'intérieur du quadrilatère suivi.
    /// 16 points répartis dans chaque cellule réduisent l'aliasing et le moiré.
    static func signature(_ buffer: CVPixelBuffer, quad: Quad) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard w > 8, h > 8 else { return nil }
        let px = base.assumingMemoryBound(to: UInt8.self)
        let corners = quad.points
        guard corners.count == 4, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let tl = corners[0], tr = corners[1], br = corners[2], bl = corners[3]
        let gx = SlideChange.width, gy = SlideChange.height, samples = 4
        var out = [UInt8](repeating: 0, count: gx * gy)
        for j in 0..<gy {
            for i in 0..<gx {
                var sum = 0
                for sy in 0..<samples {
                    let v = 0.025 + 0.95 * (CGFloat(j) + (CGFloat(sy) + 0.5) / CGFloat(samples)) / CGFloat(gy)
                    let lx = tl.x + (bl.x - tl.x) * v, ly = tl.y + (bl.y - tl.y) * v
                    let rx = tr.x + (br.x - tr.x) * v, ry = tr.y + (br.y - tr.y) * v
                    for sx in 0..<samples {
                        let u = 0.025 + 0.95 * (CGFloat(i) + (CGFloat(sx) + 0.5) / CGFloat(samples)) / CGFloat(gx)
                        let x = min(w - 1, max(0, Int((lx + (rx - lx) * u) * CGFloat(w))))
                        let y = min(h - 1, max(0, Int((ly + (ry - ly) * u) * CGFloat(h))))
                        sum += Int(px[y * row + x])
                    }
                }
                out[j * gx + i] = UInt8(sum / (samples * samples))
            }
        }
        return out
    }
}

extension CameraCapturePipeline: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let id = photo.resolvedSettings.uniqueID
        sessionQueue.async { [self] in
            guard let request = photoRequests.removeValue(forKey: id) else { return }
            deliver(request, data)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let id = resolvedSettings.uniqueID
        // Une erreur finale sans callback de traitement doit aussi libérer l'UI.
        guard error != nil else { return }
        sessionQueue.async { [self] in
            guard let request = photoRequests.removeValue(forKey: id) else { return }
            deliver(request, nil)
        }
    }
}
