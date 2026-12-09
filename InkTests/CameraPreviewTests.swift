import XCTest
import SwiftUI
import UIKit
@testable import Sidenotes

final class CameraPreviewTests: XCTestCase {
    func testRG133CameraLensStopsMatchAvailableHardware() {
        let triple = CameraCapturePipeline.ZoomLimits(minimum: 1, maximum: 30, wide: 2,
                                                     switchFactors: [2, 6], current: 1)
        XCTAssertEqual(triple.lensStops, [0.5, 1, 3])
        XCTAssertEqual(triple.clamp(0.1), 0.5)
        XCTAssertEqual(triple.clamp(20), 15)
        XCTAssertEqual(triple.clamp(2.4), 2.4, accuracy: 0.0001)
        let single = CameraCapturePipeline.ZoomLimits(minimum: 1, maximum: 5, wide: 1)
        XCTAssertEqual(single.lensStops, [1])
        let dual = CameraCapturePipeline.ZoomLimits(minimum: 2, maximum: 4, wide: 2, switchFactors: [2, 6])
        XCTAssertEqual(dual.lensStops, [1])
        XCTAssertEqual(dual.clamp(0.5), 1)
        XCTAssertEqual(dual.clamp(.infinity), 1)
    }

    /// Sans matériel caméra : faire réellement relayout du UIViewRepresentable,
    /// sans démarrer la session ni demander d'autorisation au simulateur.
    @MainActor
    func testRG129CameraPreviewIdentitySurvivesRotation() throws {
        let camera = CameraService()
        let root = GeometryReader { geometry in
            CameraPreviewLayout(sideShutter: geometry.size.width > geometry.size.height,
                                preview: CameraPreview(camera: camera), shutter: Color.clear)
        }
        let host = UIHostingController(rootView: root)
        let parent = UIViewController()
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 800))
        }
        window.rootViewController = parent
        window.isHidden = false
        defer {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            window.isHidden = true
            window.rootViewController = nil
        }
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)

        func find(_ view: UIView) -> PreviewUIView? {
            if let preview = view as? PreviewUIView { return preview }
            for child in view.subviews {
                if let preview = find(child) { return preview }
            }
            return nil
        }
        func resize(_ size: CGSize, expectedWidth: CGFloat) throws -> PreviewUIView {
            host.view.frame = CGRect(origin: .zero, size: size)
            let deadline = Date().addingTimeInterval(3)
            repeat {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                if let preview = find(host.view), abs(preview.bounds.width - expectedWidth) < 1 {
                    return preview
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < deadline
            let preview = try XCTUnwrap(find(host.view), "Aperçu absent après changement de taille")
            XCTAssertEqual(preview.bounds.width, expectedWidth, accuracy: 1)
            return preview
        }

        let portrait = try resize(CGSize(width: 320, height: 640), expectedWidth: 320)
        XCTAssertTrue(portrait.previewLayer.session === camera.session)
        for _ in 0..<3 {
            let landscape = try resize(CGSize(width: 640, height: 320), expectedWidth: 536)
            XCTAssertTrue(landscape === portrait, "La rotation ne doit pas recréer le UIView")
            XCTAssertTrue(landscape.previewLayer === portrait.previewLayer)
            XCTAssertTrue(landscape.previewLayer.session === camera.session)
            let returned = try resize(CGSize(width: 320, height: 640), expectedWidth: 320)
            XCTAssertTrue(returned === portrait, "Le retour portrait garde le même aperçu")
        }
    }
}
