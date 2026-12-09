import XCTest
import SwiftUI
import UIKit
@testable import Sidenotes

final class HorizonsRenderingTests: XCTestCase {
    @MainActor
    func testRG138RisoPrintDoesNotBleedIntoPaper() throws {
        // Même composant et même placement que la couverture, sans le grain
        // du papier pour pouvoir vérifier les pixels transparents aux marges.
        let bounds = RisoPrintBlock.bounds
        XCTAssertEqual(bounds, CGRect(x: 48, y: 67, width: 499, height: 523))
        let renderer = ImageRenderer(content: ZStack(alignment: .topLeading) {
            Color.clear
            RisoPrintBlock(color: .white, ink: .black)
                .position(x: bounds.midX, y: bounds.midY)
        }.frame(width: 595, height: 842))
        renderer.scale = 1
        renderer.isOpaque = false
        let image = try XCTUnwrap(renderer.uiImage?.cgImage)
        XCTAssertEqual(image.width, 595)
        XCTAssertEqual(image.height, 842)
        let width = image.width, height = image.height
        guard width == 595, height == 842 else { return }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { raw in
            let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // La dernière colonne de points (x = 545) reste présente, mais rien
        // ne franchit x = 547. Le scan vertical est indépendant de l'orientation
        // des lignes du CGContext.
        var marginIsClear = true
        var hasLastColumnInk = false
        for y in 0..<height {
            for x in 0..<48 where rgba[(y * width + x) * 4 + 3] != 0 {
                marginIsClear = false
            }
            for x in 547..<width where rgba[(y * width + x) * 4 + 3] != 0 {
                marginIsClear = false
            }
            let pixel = (y * width + 545) * 4
            if rgba[pixel + 3] > 240 && rgba[pixel] < 128 {
                hasLastColumnInk = true
            }
        }
        XCTAssertTrue(marginIsClear, "La trame ne déborde pas sur les marges du papier")
        XCTAssertTrue(hasLastColumnInk, "Le rognage ne supprime pas la dernière colonne de points")
    }
}
