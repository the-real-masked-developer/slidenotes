import XCTest
import UIKit
import PencilKit
@testable import Sidenotes

final class GPenTRasterTests: XCTestCase {
    @MainActor
    func testInkWidthAndSerialization() throws {
        for nib in [GPenTMath.Nib.ball, .fountain, .brush] {
            let type: PKInk.InkType = nib == .ball ? .monoline : .pen
            let range = GPenTMath.nominalRange(nib)
            var previous: CGFloat = 0
            for nominal in [range.lowerBound, 1, 2, 4, 8, range.upperBound] {
                let width = GPenTMath.width(nib, nominal: nominal, pressure: 0.5,
                                           direction: 0, azimuth: nil, altitude: nil,
                                           pressureEnabled: true, tiltEnabled: false)
                let samples: [(CGPoint, TimeInterval, CGFloat)] = (0...40).map {
                    (CGPoint(x: 20 + $0 * 2, y: 30), Double($0) * 0.01, width)
                }
                let stroke = GPenTEngine.makeStroke(type: type, color: .black, samples: samples, created: Date())
                let live = PKDrawing(strokes: [stroke])
                let saved = try PKDrawing(data: live.dataRepresentation())
                let a = try opticalWidth(live)
                let b = try opticalWidth(saved)
                XCTAssertGreaterThan(a, 0.15, "\(nib), \(nominal): visible")
                XCTAssertGreaterThan(b, 0.15, "\(nib), \(nominal): visible après enregistrement")
                XCTAssertGreaterThanOrEqual(a + 0.05, previous, "Progression raster")
                XCTAssertLessThanOrEqual(abs(a - b), max(0.125, a * 0.05), "Aperçu et trait sérialisé")
                XCTAssertLessThanOrEqual(abs(a - width), max(0.45, width * 0.25), "Largeur optique attendue")
                previous = a
            }
        }
    }

    @MainActor
    private func opticalWidth(_ drawing: PKDrawing) throws -> CGFloat {
        let scale: CGFloat = 4
        let image = drawing.image(from: CGRect(x: 0, y: 0, width: 120, height: 60), scale: scale)
        let cg = try XCTUnwrap(image.cgImage)
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        return try pixels.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: w, height: h,
                                                    bitsPerComponent: 8, bytesPerRow: w * 4,
                                                    space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = raw.bindMemory(to: UInt8.self)
            var coverage: CGFloat = 0
            for x in (w / 2 - 4)...(w / 2 + 4) {
                for y in 0..<h { coverage += CGFloat(bytes[(y * w + x) * 4 + 3]) / 255 }
            }
            return coverage / (9 * scale)
        }
    }
}
