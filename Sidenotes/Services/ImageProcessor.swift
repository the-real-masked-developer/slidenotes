import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

enum ImageProcessor {
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// Décode la photo (JPEG/HEIC) en appliquant l'orientation EXIF → image "droite".
    static func uprightImage(from data: Data) -> CGImage? {
        guard var ci = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
        return context.createCGImage(ci, from: ci.extent)
    }

    /// Redresse la perspective du quad, réduit à `maxDimension` et améliore éventuellement l'image.
    static func crop(_ cg: CGImage, quad: Quad, enhance: Bool, maxDimension: CGFloat = 2400) -> UIImage? {
        let input = CIImage(cgImage: cg)
        let w = input.extent.width, h = input.extent.height
        func p(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * w, y: (1 - n.y) * h) }

        let f = CIFilter.perspectiveCorrection()
        f.inputImage = input
        f.topLeft = p(quad.topLeft)
        f.topRight = p(quad.topRight)
        f.bottomRight = p(quad.bottomRight)
        f.bottomLeft = p(quad.bottomLeft)
        guard var out = f.outputImage else { return nil }
        out = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))

        let longSide = max(out.extent.width, out.extent.height)
        if longSide > maxDimension {
            let scale = CIFilter.lanczosScaleTransform()
            scale.inputImage = out
            scale.scale = Float(maxDimension / longSide)
            scale.aspectRatio = 1
            out = scale.outputImage ?? out
        }
        if enhance { out = enhanced(out) }
        guard let result = context.createCGImage(out, from: out.extent.integral) else { return nil }
        return UIImage(cgImage: result)
    }

    /// Retouche (désactivée par défaut) : lumière et contraste seulement, puis légère netteté.
    /// Les couleurs de la photo ne changent pas : pas de vivacité, pas de balance des blancs, saturation intacte.
    static func enhanced(_ image: CIImage) -> CIImage {
        let extent = image.extent
        var out = image
        let colorFilters: Set<String> = ["CIVibrance", "CIFaceBalance", "CITemperatureAndTint", "CIWhitePointAdjust"]
        for filter in out.autoAdjustmentFilters(options: [.redEye: false]) where !colorFilters.contains(filter.name) {
            filter.setValue(out, forKey: kCIInputImageKey)
            out = filter.outputImage ?? out
        }
        let controls = CIFilter.colorControls()
        controls.inputImage = out
        controls.contrast = 1.04
        controls.saturation = 1
        out = controls.outputImage ?? out
        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = out
        sharpen.sharpness = 0.45
        out = sharpen.outputImage ?? out
        return out.cropped(to: extent)
    }

    /// Miniature rapide (sans décoder toute l'image).
    static func thumbnail(url: URL, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Le cache UIKit appartient à l'acteur de l'interface ; le décodage reste détaché.
@MainActor
enum ThumbnailCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 100
        return cache
    }()

    static func load(url: URL, key: String, maxPixel: Int = 600) async -> UIImage? {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let img = await Task.detached(priority: .userInitiated) {
            ImageProcessor.thumbnail(url: url, maxPixel: maxPixel)
        }.value
        if let img, let cg = img.cgImage { cache.setObject(img, forKey: key as NSString, cost: cg.bytesPerRow * cg.height) }
        return img
    }
}
