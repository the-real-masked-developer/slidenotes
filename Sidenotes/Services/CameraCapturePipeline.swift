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
        var opportunity = false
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
    private var exposureRequest: UUID?
    private var exposurePhotoID: Int64?
    private var lastDetection: CFTimeInterval = 0
    private var lastContourCheck: CFTimeInterval = 0
    private var contourEpoch: UInt64?
    private var lastVisibilityCheck: CFTimeInterval = 0
    private var visibilityEpoch: UInt64?
    private var visibilityReference: [UInt8]?
    private var visibilityStreak = 0
    private let analysis = OSAllocatedUnfairLock(initialState: Analysis())
    private let onReady: @MainActor @Sendable (UInt64, ZoomLimits?) -> Void
    private let onFrame: @MainActor @Sendable (UInt64, UInt64, [Quad], [UInt8]?) -> Void
    private let onPhoto: @MainActor @Sendable (UUID, Data?) -> Void
    private let onOpportunity: @MainActor @Sendable (UInt64, UInt64) -> Void

    init(onReady: @escaping @MainActor @Sendable (UInt64, ZoomLimits?) -> Void,
         onFrame: @escaping @MainActor @Sendable (UInt64, UInt64, [Quad], [UInt8]?) -> Void,
         onPhoto: @escaping @MainActor @Sendable (UUID, Data?) -> Void,
         onOpportunity: @escaping @MainActor @Sendable (UInt64, UInt64) -> Void = { _, _ in }) {
        self.onReady = onReady
        self.onFrame = onFrame
        self.onPhoto = onPhoto
        self.onOpportunity = onOpportunity
        super.init()
    }

    func setAnalysis(generation: UInt64, paused: Bool, continuous: Bool) {
        analysis.withLock { state in
            guard state.generation != generation || state.paused != paused ||
                state.continuous != continuous else { return }
            if state.generation != generation || state.continuous != continuous || state.paused != paused {
                state.quad = nil
                state.signature = nil
                state.opportunity = false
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

    func setQuad(_ quad: Quad?) {
        analysis.withLock { state in
            guard state.quad != quad else { return }
            state.quad = quad; state.signature = nil; state.epoch &+= 1
        }
    }
    func acceptsOpportunity(generation: UInt64, epoch: UInt64) -> Bool {
        analysis.withLock { !$0.paused && $0.opportunity && $0.generation == generation && $0.epoch == epoch }
    }
    func setOpportunity(_ active: Bool) {
        analysis.withLock { state in state.opportunity = active && !state.paused && state.continuous }
    }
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
            restoreCourseExposure()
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


    func capture(request: UUID, angle: CGFloat, flashRaw: Int, courseFrequency: Int? = nil) {
        sessionQueue.async { [self] in
            guard configured, session.isRunning,
                  let connection = photoOutput.connection(with: .video), connection.isActive else {
                deliver(request, nil)
                return
            }
            if let courseFrequency, let device, flashRaw == AVCaptureDevice.FlashMode.off.rawValue,
               device.isExposureModeSupported(.custom),
               let plan = CourseExposure.plan(seconds: CMTimeGetSeconds(device.exposureDuration), iso: Double(device.iso),
                                              minDuration: CMTimeGetSeconds(device.activeFormat.minExposureDuration),
                                              maxDuration: CMTimeGetSeconds(device.activeFormat.maxExposureDuration),
                                              minISO: Double(device.activeFormat.minISO), maxISO: Double(device.activeFormat.maxISO),
                                              frequency: courseFrequency),
               (try? device.lockForConfiguration()) != nil {
                exposureRequest = request
                device.setExposureModeCustom(duration: CMTime(seconds: plan.duration, preferredTimescale: 60_000),
                                             iso: Float(plan.iso)) { [weak self] _ in
                    guard let self else { return }
                    self.sessionQueue.async { [self] in
                        guard exposureRequest == request, exposurePhotoID == nil else { return }
                        submitPhoto(request: request, angle: angle, flashRaw: flashRaw, customExposure: true)
                    }
                }
                device.unlockForConfiguration()
                // Ne jamais bloquer « Terminer » si le matériel ne confirme pas le réglage.
                sessionQueue.asyncAfter(deadline: .now() + 1.0) { [self] in
                    guard exposureRequest == request, exposurePhotoID == nil else { return }
                    restoreCourseExposure()
                    submitPhoto(request: request, angle: angle, flashRaw: flashRaw, customExposure: false)
                }
                return
            }
            submitPhoto(request: request, angle: angle, flashRaw: flashRaw, customExposure: false)
        }
    }

    private func submitPhoto(request: UUID, angle: CGFloat, flashRaw: Int, customExposure: Bool) {
        guard configured, session.isRunning, let connection = photoOutput.connection(with: .video),
              connection.isActive else {
            if customExposure { restoreCourseExposure() }
            deliver(request, nil)
            return
        }
        let settings = AVCapturePhotoSettings()
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        // Apple : .speed est nécessaire pour respecter durée et ISO imposés.
        settings.photoQualityPrioritization = customExposure ? .speed : .balanced
        let mode = AVCaptureDevice.FlashMode(rawValue: flashRaw) ?? .off
        settings.flashMode = photoOutput.supportedFlashModes.contains(mode) ? mode : .off
        photoRequests[settings.uniqueID] = request
        if customExposure { exposurePhotoID = settings.uniqueID }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    private func restoreCourseExposure() {
        guard exposureRequest != nil else { return }
        exposureRequest = nil
        exposurePhotoID = nil
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.unlockForConfiguration()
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
            guard exposureRequest == nil, let device, (try? device.lockForConfiguration()) != nil else { return }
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
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Sonde de 384 pixels à ~3 Hz uniquement si un secours attend une
        // meilleure vue. La détection complète reste strictement à 1 Hz.
        if state.opportunity, let quad = state.quad, !ProcessInfo.processInfo.isLowPowerModeEnabled,
           ProcessInfo.processInfo.thermalState != .serious, ProcessInfo.processInfo.thermalState != .critical {
            if visibilityEpoch != state.epoch { visibilityEpoch = state.epoch; visibilityReference = nil; visibilityStreak = 0 }
            if now - lastVisibilityCheck >= 0.33 {
                lastVisibilityCheck = now
                if let sample = Self.visibilitySample(buffer, quad: quad) {
                    if let reference = visibilityReference, CourseVisibilityProbe.significant(reference, sample) {
                        visibilityStreak += 1
                        if visibilityStreak >= 2 {
                            visibilityReference = sample; visibilityStreak = 0
                            let callback = onOpportunity
                            DispatchQueue.main.async { callback(state.generation, state.epoch) }
                        }
                    } else {
                        if visibilityReference == nil { visibilityReference = sample }
                        visibilityStreak = 0
                    }
                }
            }
        } else { visibilityReference = nil; visibilityStreak = 0 }
        guard now - lastDetection > interval else { return }
        lastDetection = now
        let constrained = ProcessInfo.processInfo.isLowPowerModeEnabled ||
            ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical
        let contourInterval = CourseWorkPolicy.contourInterval(locked: state.quad != nil,
                                                               seekingBetterView: state.opportunity, constrained: constrained)
        let checkContour = !state.continuous || state.quad == nil || contourEpoch != state.epoch || now-lastContourCheck >= contourInterval
        let candidates: [Quad]
        if checkContour {
            contourEpoch = state.epoch; lastContourCheck = now
            candidates = QuadDetector.detectLiveCandidates(in: buffer, locked: state.continuous ? state.quad : nil, course: state.continuous)
        } else { candidates = [] }
        // Même image pour la géométrie et l'empreinte. La zone suivie lissée
        // évite le scintillement des contours ; aucun résultat ancien si elle disparaît.
        var signature: [UInt8]?
        if state.continuous, let quad = state.quad,
           (candidates.isEmpty || candidates.contains(where: { CourseTargetGeometry.matches($0.points, anchor: quad.points) })) {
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

    private static func visibilitySample(_ buffer: CVPixelBuffer, quad: Quad) -> [UInt8]? {
        guard CVPixelBufferGetPlaneCount(buffer) > 0,
              let projection = CourseTargetGeometry.Projection(quad.points) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard w > 8, h > 8 else { return nil }
        let px = base.assumingMemoryBound(to: UInt8.self)
        let gw = CourseVisibilityProbe.width, gh = CourseVisibilityProbe.height
        var result = [UInt8](repeating: 0, count: CourseVisibilityProbe.count)
        for y in 0..<gh { for x in 0..<gw {
            let p = projection.point(u: (CGFloat(x)+0.5)/CGFloat(gw), v: (CGFloat(y)+0.5)/CGFloat(gh))
            guard p.x.isFinite, p.y.isFinite else { return nil }
            let sx = min(w-1, max(0, Int(p.x*CGFloat(w)))), sy = min(h-1, max(0, Int(p.y*CGFloat(h))))
            result[y*gw+x] = px[sy*row+sx]
        } }
        return result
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
        guard let projection = CourseTargetGeometry.Projection(corners) else { return nil }
        let gx = SlideChange.width, gy = SlideChange.height, samples = 4
        let uvBase = CVPixelBufferGetPlaneCount(buffer) > 1 ? CVPixelBufferGetBaseAddressOfPlane(buffer, 1) : nil
        let uv = uvBase?.assumingMemoryBound(to: UInt8.self)
        let uw = uv == nil ? 0 : CVPixelBufferGetWidthOfPlane(buffer, 1)
        let uh = uv == nil ? 0 : CVPixelBufferGetHeightOfPlane(buffer, 1)
        let ur = uv == nil ? 0 : CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let color = uv != nil && uw > 0 && uh > 0 && ur >= uw * 2
        let detailStart = gx * gy * (color ? 3 : 1), detailWidth = gx * 2
        var out = [UInt8](repeating: 0, count: detailStart + gx * gy * 4)
        for j in 0..<gy {
            for i in 0..<gx {
                var sum = 0, cb = 0, cr = 0
                var d00 = 0, d01 = 0, d10 = 0, d11 = 0
                for sy in 0..<samples {
                    let v = 0.025 + 0.95 * (CGFloat(j) + (CGFloat(sy) + 0.5) / CGFloat(samples)) / CGFloat(gy)
                    for sx in 0..<samples {
                        let u = 0.025 + 0.95 * (CGFloat(i) + (CGFloat(sx) + 0.5) / CGFloat(samples)) / CGFloat(gx)
                        let point = projection.point(u: u, v: v)
                        let x = min(w - 1, max(0, Int(point.x * CGFloat(w))))
                        let y = min(h - 1, max(0, Int(point.y * CGFloat(h))))
                        let luminance = Int(px[y * row + x])
                        sum += luminance
                        if sy < 2 { if sx < 2 { d00 += luminance } else { d01 += luminance } }
                        else { if sx < 2 { d10 += luminance } else { d11 += luminance } }
                        if color, let uv {
                            let cx = min(uw - 1, max(0, Int(point.x * CGFloat(uw))))
                            let cy = min(uh - 1, max(0, Int(point.y * CGFloat(uh))))
                            cb += Int(uv[cy * ur + cx * 2]); cr += Int(uv[cy * ur + cx * 2 + 1])
                        }
                    }
                }
                let index = j * gx + i
                out[index] = UInt8(sum / (samples * samples))
                let detail = detailStart + j * 2 * detailWidth + i * 2
                out[detail] = UInt8(d00 / 4); out[detail + 1] = UInt8(d01 / 4)
                out[detail + detailWidth] = UInt8(d10 / 4); out[detail + detailWidth + 1] = UInt8(d11 / 4)
                if color {
                    out[gx * gy + index] = UInt8(cb / (samples * samples))
                    out[2 * gx * gy + index] = UInt8(cr / (samples * samples))
                }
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
            if exposurePhotoID == id { restoreCourseExposure() }
            guard let request = photoRequests.removeValue(forKey: id) else { return }
            deliver(request, data)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let id = resolvedSettings.uniqueID
        // Une erreur finale sans callback de traitement doit aussi libérer l'UI.
        guard error != nil else { return }
        sessionQueue.async { [self] in
            if exposurePhotoID == id { restoreCourseExposure() }
            guard let request = photoRequests.removeValue(forKey: id) else { return }
            deliver(request, nil)
        }
    }
}
