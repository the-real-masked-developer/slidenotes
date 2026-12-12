import Foundation
import UIKit
import Vision
import CoreVideo
import CoreGraphics

/// Aucun traitement continu lourd : analyse de la photo originale seulement.
struct CoursePhotoAssessment: Sendable {
    let quad: Quad?
    let signature: [UInt8]
    let mask: [UInt8]?
    let metrics: CoursePhotoMetrics

    func same(as other: Self) -> Bool {
        guard quad != nil, other.quad != nil, let mask, let otherMask = other.mask else { return false }
        return CoursePhotoIdentity.same(signature, maskA: mask, other.signature, maskB: otherMask)
    }
}

enum CoursePhotoEvaluator {
    static func assess(_ data: Data) -> CoursePhotoAssessment? {
        guard let original = ImageProcessor.uprightImage(from: data) else { return nil }
        // La recherche approfondie refuse les contours ambigus ; conserver le plein cadre.
        let quad = QuadDetector.detect(in: original, thorough: true)
        let selected = quad ?? .full
        guard let cropped = ImageProcessor.crop(original, quad: selected, enhance: false, maxDimension: 640)?.cgImage,
              let gray = raster(cropped, width: cropped.width, height: cropped.height),
              let signature = raster(cropped, width: SlideChange.width, height: SlideChange.height) else { return nil }
        let mask = personMask(cropped)
        let top = hypot((selected.topRight.x - selected.topLeft.x) * CGFloat(original.width),
                        (selected.topRight.y - selected.topLeft.y) * CGFloat(original.height))
        let bottom = hypot((selected.bottomRight.x - selected.bottomLeft.x) * CGFloat(original.width),
                           (selected.bottomRight.y - selected.bottomLeft.y) * CGFloat(original.height))
        let metrics = CoursePhotoMetrics.measure(gray, width: cropped.width, height: cropped.height,
                                                  mask: mask, sourceWidth: Int(min(top, bottom)), hasCrop: quad != nil)
        return .init(quad: quad, signature: signature, mask: mask, metrics: metrics)
    }

    private static func raster(_ cg: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }

    private static func personMask(_ cg: CGImage) -> [UInt8]? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .fast
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let buffer = request.results?.first?.pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        guard w > 0, h > 0 else { return nil }
        let p = base.assumingMemoryBound(to: UInt8.self)
        let gw = SlideChange.width, gh = SlideChange.height
        var raw = [UInt8](repeating: 0, count: SlideChange.count)
        for y in 0..<gh {
            for x in 0..<gw {
                let sx = min(w - 1, (2 * x + 1) * w / (2 * gw))
                let sy = min(h - 1, (2 * y + 1) * h / (2 * gh))
                raw[y * gw + x] = p[sy * row + sx] >= 100 ? 1 : 0
            }
        }
        // Dilatation bornée : les bords incertains d'une silhouette ne deviennent
        // pas des changements de lettres.
        var mask = raw
        for y in 0..<gh {
            for x in 0..<gw where raw[y * gw + x] != 0 {
                for yy in max(0, y - 1)...min(gh - 1, y + 1) {
                    for xx in max(0, x - 1)...min(gw - 1, x + 1) { mask[yy * gw + xx] = 1 }
                }
            }
        }
        return mask
    }
}

/// Brouillon durable, séparé par carnet ET appareil. L'original n'est jamais
/// modifié par l'évaluateur. Un UUID reste identique lors de l'envoi/reprise.
struct CourseCaptureDraft: Codable, Sendable {
    var id = UUID()
    var created = Date()
    let data: Data
    let autoCrop: Bool
    var chosen: Quad? = nil
    var warning: String? = "Qualité non vérifiée : cliché de secours."
}

struct CourseDraftStore: Equatable, Sendable {
    let folder: URL

    static func local(_ notebook: UUID) -> Self {
        .init(folder: root.appendingPathComponent("local-" + notebook.uuidString, isDirectory: true))
    }
    static func remote(_ target: DirectCaptureTarget) -> Self {
        .init(folder: root.appendingPathComponent(target.device.uuidString + "-" + target.notebook.uuidString, isDirectory: true))
    }
    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CourseCaptureDrafts", isDirectory: true)
    }
    private func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".draft") }
    func save(_ draft: CourseCaptureDraft) throws {
        guard !draft.data.isEmpty, draft.data.count <= DirectCapturePhoto.maximumBytes else { throw DirectCaptureError.invalid }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url(draft.id).path) {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
                .filter { $0.pathExtension == "draft" }
            let bytes = try files.reduce(0) { total, file in
                total + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
            guard files.count < 500, bytes + draft.data.count + 4096 <= 512 * 1024 * 1024 else { throw DirectCaptureError.full }
        }
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        try encoder.encode(draft).write(to: url(draft.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func pendingIDs() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "draft" }
            .map { file -> (UUID, Date) in
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { throw DirectCaptureError.invalid }
                let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
                return (id, date)
            }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }
    func read(_ id: UUID) throws -> CourseCaptureDraft {
        let file = url(id)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= DirectCapturePhoto.maximumBytes + 65536 else { throw DirectCaptureError.invalid }
        let draft = try PropertyListDecoder().decode(CourseCaptureDraft.self, from: Data(contentsOf: file))
        guard draft.id == id, !draft.data.isEmpty else { throw DirectCaptureError.invalid }
        return draft
    }
    func remove(_ id: UUID) throws {
        let file = url(id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
