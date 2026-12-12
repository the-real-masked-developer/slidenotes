import Foundation
import UIKit
import CoreGraphics

/// Fusion de deux vrais clichés seulement. Le récepteur exécute ce travail
/// ponctuel à la clôture d'une diapo ; jamais dans la boucle vidéo.
/// Un résultat insuffisamment corroboré déclenche le repli en vue séparée.
enum CoursePhotoFusion {
    static func mayCombine(base: CoursePhotoAssessment, donor: CoursePhotoAssessment) -> Bool {
        guard let a = base.mask, let b = donor.mask, base.quad != nil, donor.quad != nil,
              base.metrics.obscured > 0.002, donor.metrics.obscured > 0.002,
              base.metrics.sourceWidth >= 700, donor.metrics.sourceWidth >= 700,
              base.metrics.sharpness >= 12, donor.metrics.sharpness >= 12,
              base.metrics.contrast >= 25, donor.metrics.contrast >= 25,
              base.metrics.stripes < 3, donor.metrics.stripes < 3,
              a.count == SlideChange.count, b.count == SlideChange.count,
              zip(a,b).allSatisfy({ $0.0 == 0 || $0.1 == 0 }) else { return false }
        return true
    }

    static func eligible(base: CoursePhotoAssessment, donor: CoursePhotoAssessment) -> Bool {
        guard mayCombine(base: base, donor: donor), base.same(as: donor) else { return false }
        let shared = base.text.filter { line in
            CourseTextEvidence.normalized(line.text).count >= 4 &&
                CourseTextEvidence.corroborates([line], donor.text)
        }
        // Un logo ou un titre partagé seul n'est pas une preuve suffisante.
        return Set(shared.map { CourseTextEvidence.normalized($0.text) }).count >= 2
    }

    static func compose(baseData: Data, base: CoursePhotoAssessment, donorData: Data, donor: CoursePhotoAssessment) -> UIImage? {
        guard eligible(base: base, donor: donor), let aq = base.quad, let bq = donor.quad,
              let am = base.mask, let bm = donor.mask,
              SlideChange.hasDetail(base.signature), SlideChange.hasDetail(donor.signature) else { return nil }
        let fw = SlideChange.width*2, fh = SlideChange.height*2
        func expanded(_ m: [UInt8]) -> [UInt8] {
            (0..<(fw*fh)).map { m[($0/fw/2)*SlideChange.width+($0%fw/2)] }
        }
        let a = Array(base.signature.suffix(fw*fh)), b = Array(donor.signature.suffix(fw*fh))
        guard let plan = CourseFusionEvidence.plan(base: a, donor: b, baseMask: expanded(am), donorMask: expanded(bm), width: fw, height: fh) else { return nil }
        // Décoder séquentiellement, borner la dérivée à 2400 px, jamais conserver
        // deux originaux décompressés en pleine résolution en même temps.
        let first = autoreleasepool { () -> CGImage? in
            guard let cg = ImageProcessor.uprightImage(from: baseData) else { return nil }
            return ImageProcessor.crop(cg, quad: aq, enhance: false)?.cgImage
        }
        let second = autoreleasepool { () -> CGImage? in
            guard let cg = ImageProcessor.uprightImage(from: donorData) else { return nil }
            return ImageProcessor.crop(cg, quad: bq, enhance: false)?.cgImage
        }
        guard let first, let second, first.width > 0, first.height > 0, second.width > 0, second.height > 0 else { return nil }
        let ar = Double(first.width)/Double(first.height), br = Double(second.width)/Double(second.height)
        guard abs(ar/br-1) <= 0.005 else { return nil }
        let w = min(first.width,second.width), h = min(first.height,second.height)
        guard w >= 700, h >= 300, w <= 2400, h <= 2400,
              var lhs = rgba(first, width: w, height: h),
              let rhs = rgba(second, width: w, height: h) else { return nil }
        // Contrôle supplémentaire haute résolution sur les zones communes.
        // Un changement de couleur, un mauvais alignement ou un raccord visible
        // sont des raisons de conserver deux vues séparées.
        var checked = 0, errors = 0, edgeChecks = 0
        for y in stride(from: 0, to: h, by: 4) { for x in stride(from: 0, to: w, by: 4) {
            let gx=x*SlideChange.width/w, gy=y*SlideChange.height/h, cell=gy*SlideChange.width+gx
            guard am[cell] == 0, bm[cell] == 0 else { continue }
            let i=(y*w+x)*4
            let diff = max(abs(Int(lhs[i])-Int(rhs[i])),abs(Int(lhs[i+1])-Int(rhs[i+1])),abs(Int(lhs[i+2])-Int(rhs[i+2])))
            checked += 1
            if diff > 18 { errors += 1 }
            if gx > 0 && gx < SlideChange.width-1 && gy > 0 && gy < SlideChange.height-1 &&
                [cell-1,cell+1,cell-SlideChange.width,cell+SlideChange.width].contains(where: { am[$0] != 0 }) {
                edgeChecks += 1
                if diff > 22 { return nil }
            }
        } }
        guard checked >= 1000, errors*100 <= checked*2, edgeChecks >= 20 else { return nil }
        // Sélection franche : pas de pixels inventés, pas de lissage des lettres.
        for y in 0..<h { for x in 0..<w {
            guard plan.donor[(y*fh/h)*fw+x*fw/w] == 1 else { continue }
            let i=(y*w+x)*4
            lhs[i]=rhs[i]; lhs[i+1]=rhs[i+1]; lhs[i+2]=rhs[i+2]; lhs[i+3]=255
        } }
        let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue))
        guard let provider = CGDataProvider(data: Data(lhs) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w*4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider,
                               decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let lines = CoursePhotoEvaluator.textEvidence(cg, mask: [UInt8](repeating: 0, count: SlideChange.count))
        guard CourseTextEvidence.preserves(base.text, lines), CourseTextEvidence.preserves(donor.text, lines) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func rgba(_ cg: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width*height*4)
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }
}
