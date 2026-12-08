import XCTest
import Metal
import PencilKit
import UIKit
@testable import Sidenotes

final class Metal4RenderingTests: XCTestCase {
    func testM02DirtyTilesAndStaleGPUReceipts() throws {
        let grid = try XCTUnwrap(RenderTileGrid(width: 600, height: 600))
        let page = UUID(), scene = UUID()
        let a = RenderTileAddress(page: page, scene: scene, tile: .init(x: 0, y: 0))
        let b = RenderTileAddress(page: page, scene: scene, tile: .init(x: 2, y: 2))
        XCTAssertEqual(grid.changed(from: CGRect(x: 1, y: 1, width: 3, height: 3),
                                    to: CGRect(x: 550, y: 550, width: 3, height: 3),
                                    padding: 1), [a.tile, b.tile])
        XCTAssertEqual(grid.tiles(intersecting: CGRect(x: 0, y: 0, width: 256, height: 256)), [a.tile])
        XCTAssertEqual(grid.rect(for: b.tile)?.size, CGSize(width: 88, height: 88))
        var demand = RenderDemand()
        XCTAssertFalse(demand.hasWork)
        demand.setVisible([a, b])
        let first = try XCTUnwrap(demand.begin(maxTiles: 2))
        XCTAssertNil(demand.begin(maxTiles: 2))
        demand.invalidate([a])
        XCTAssertEqual(demand.complete(first, succeeded: [a, b]), [b])
        let next = try XCTUnwrap(demand.begin(maxTiles: 2))
        XCTAssertEqual(Set(next.versions.keys), [a])
        demand.setActive(false)
        XCTAssertTrue(demand.complete(next, succeeded: [a]).isEmpty)
        XCTAssertFalse(demand.hasWork)
        demand.setActive(true)
        let resumed = try XCTUnwrap(demand.begin(maxTiles: 2))
        XCTAssertEqual(demand.complete(resumed, succeeded: [a, b]), [a, b])
        XCTAssertFalse(demand.hasWork)
        XCTAssertNil(demand.begin(maxTiles: 2))
        demand.setVisible([])
        demand.invalidate([a])
        XCTAssertFalse(demand.hasWork)
    }

    @MainActor
    func testM02Metal4FactorProductAndNoWorkAtIdle() async throws {
        #if targetEnvironment(simulator)
        // Les protocoles MTL4 ne sont pas déclarés dans ce SDK simulateur.
        // Vérifier le contrat événementiel de repli, pas une exécution GPU fictive.
        var demand = RenderDemand()
        XCTAssertFalse(demand.hasWork)
        XCTAssertNil(demand.begin(maxTiles: 4))
        print("M02: Metal 4 à valider sur appareil physique ; repli simulateur")
        #else
        guard #available(iOS 26.0, macCatalyst 26.0, *) else { return }
        // Sur simulateur / ancien GPU, le chemin de référence reste actif.
        // Pas de mesure GPU revendiquée quand cette capacité manque.
        guard let backend = Metal4FactorBackend.shared else {
            XCTAssertNil(Metal4TileRenderer())
            print("M02: Metal 4 indisponible sur ce dispositif")
            return
        }
        let base = try XCTUnwrap(backend.makeTexture(width: 1, height: 1, storage: .shared))
        let delta = try XCTUnwrap(backend.makeTexture(width: 1, height: 1, storage: .shared))
        let output = try XCTUnwrap(backend.makeTexture(width: 1, height: 1, storage: .shared))
        let region = MTLRegionMake2D(0, 0, 1, 1)
        let first: [Float16] = [0.5, 0.25, 1, 1], second: [Float16] = [0.5, 1, 0.75, 1]
        first.withUnsafeBytes { base.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        second.withUnsafeBytes { delta.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        try await backend.compose([.init(base: base, delta: delta, output: output)])
        var actual = [Float16](repeating: 0, count: 4)
        actual.withUnsafeMutableBytes { output.getBytes($0.baseAddress!, bytesPerRow: 8, from: region, mipmapLevel: 0) }
        XCTAssertEqual(actual, [0.25, 0.25, 0.75, 1])
        try await backend.compose([.init(base: base, delta: delta, output: output, dark: true)])
        actual.withUnsafeMutableBytes { output.getBytes($0.baseAddress!, bytesPerRow: 8, from: region, mipmapLevel: 0) }
        XCTAssertEqual(actual, [0.75, 1, 1, 1])

        let renderer = try XCTUnwrap(Metal4TileRenderer())
        let key = RenderTileAddress(page: UUID(), scene: UUID(), tile: .init(x: 0, y: 0))
        let idle = try await renderer.renderPending { _, _, _ in XCTFail("Travail au repos"); return .replace(.init(base)) }
        XCTAssertTrue(idle.isEmpty)
        XCTAssertEqual(renderer.submissions, 0)
        renderer.setVisible([key])
        let replaced = try await renderer.renderPending { _, _, _ in .replace(.init(base)) }
        XCTAssertEqual(replaced, [key])
        let initial = try XCTUnwrap(renderer.texture(for: key))
        renderer.invalidate([key])
        XCTAssertNil(renderer.texture(for: key))
        let appended = try await renderer.renderPending { _, _, old in
            XCTAssertEqual(old, initial.version)
            return .append(baseVersion: initial.version, delta: .init(delta))
        }
        XCTAssertEqual(appended, [key])
        XCTAssertEqual(renderer.submissions, 1)
        XCTAssertNotNil(renderer.texture(for: key))
        renderer.setActive(false)
        XCTAssertFalse(renderer.hasWork)
        XCTAssertEqual(renderer.cacheBytes, 0)
        XCTAssertNil(renderer.texture(for: key))
        #endif
    }

    #if !targetEnvironment(simulator)
    @MainActor
    func testM04SharedSurfaceKeepsBudgetUntilImageReleased() async throws {
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let backend = Metal4FactorBackend.shared, backend.device.hasUnifiedMemory else { return }
        let budget = MarkerSurfaceBudget(limit: 4 * 1024 * 1024)
        var surface: MarkerSharedSurface? = try XCTUnwrap(MarkerSharedSurface(device: backend.device, width: 64, height: 64, budget: budget))
        XCTAssertTrue(try XCTUnwrap(surface).rasterize { context in
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        })
        var image: CGImage? = try XCTUnwrap(surface?.image())
        let bytes = budget.bytes
        XCTAssertGreaterThan(bytes, 0)
        surface = nil
        XCTAssertEqual(budget.bytes, bytes)
        withExtendedLifetime(image) {}
        image = nil
        XCTAssertEqual(budget.bytes, 0)
    }
    #endif

    @MainActor
    func testM02MarkerPreparationKeepsExactCommittedPrefix() throws {
        let source = PageMarkerSource()
        func marker(_ y: CGFloat) -> PKStroke {
            GPenTEngine.makeStroke(type: .monoline, color: UIColor.yellow.withAlphaComponent(0.5),
                                  samples: [(CGPoint(x: 10, y: y), 0, 4), (CGPoint(x: 90, y: y), 0.1, 4)],
                                  created: Date())
        }
        let first = marker(20), second = marker(50)
        source.setDrawing(PKDrawing(strokes: [first]))
        guard case let .vector(original, _) = try XCTUnwrap(source.paints.first) else {
            return XCTFail("Facteur vectoriel attendu")
        }
        source.setDrawing(PKDrawing(strokes: [first, second]))
        XCTAssertEqual(source.committedCount, 2)
        guard case let .vector(kept, _) = try XCTUnwrap(source.paints.first) else {
            return XCTFail("Facteur vectoriel attendu")
        }
        XCTAssertTrue(original === kept, "Ne pas reconstruire la géométrie déjà validée")
        source.setDrawing(PKDrawing(strokes: [second]))
        XCTAssertEqual(source.committedCount, 1)
        guard case let .vector(remaining, _) = try XCTUnwrap(source.paints.first) else {
            return XCTFail("Facteur vectoriel attendu")
        }
        XCTAssertFalse(original === remaining)
    }
}
