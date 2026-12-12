import XCTest
import SwiftUI
import Metal
import PencilKit
import UIKit
@testable import Sidenotes

final class Metal4RenderingTests: XCTestCase {
    @MainActor
    func testRTI02MetalLivePreviewEligibility() {
        func allowed(_ metal: Bool, _ setting: Bool, _ nib: GPenTMath.Nib = .ball,
                     _ type: PKInk.InkType = .monoline, _ straight: Bool = false,
                     _ alpha: CGFloat = 1) -> Bool {
            GPenTEngine.permitsMetalPreview(experimentalMetal: metal, settingEnabled: setting,
                nib: nib, inkType: type, straight: straight, alpha: alpha)
        }
        XCTAssertFalse(allowed(false, false))
        XCTAssertFalse(allowed(false, true), "matériel ou source non admissible")
        XCTAssertFalse(allowed(true, false), "désactivation du réglage")
        XCTAssertTrue(allowed(true, true))
        XCTAssertTrue(allowed(true, true, .fountain, .pen))
        XCTAssertTrue(allowed(true, true, .brush, .pen))
        XCTAssertFalse(allowed(true, true, .marker))
        XCTAssertFalse(allowed(true, true, .ball, .pencil))
        XCTAssertFalse(allowed(true, true, .ball, .monoline, true))
        XCTAssertFalse(allowed(true, true, .ball, .monoline, false, 0.4))
    }

    @MainActor
    func testRTI04MarkerPreviewAdmission() {
        func allowed(_ metal: Bool, _ enabled: Bool, _ alpha: CGFloat, _ straight: Bool = false) -> Bool {
            GPenTEngine.permitsMetalMarkerPreview(experimentalMetal: metal, settingEnabled: enabled,
                inkType: .monoline, straight: straight, alpha: alpha)
        }
        XCTAssertTrue(allowed(true, true, 0.1))
        XCTAssertTrue(allowed(true, true, 0.85))
        XCTAssertFalse(allowed(true, true, 0.9))
        XCTAssertFalse(allowed(true, true, 0))
        XCTAssertFalse(allowed(false, true, 0.5))
        XCTAssertFalse(allowed(true, false, 0.5))
        XCTAssertTrue(allowed(true, true, 0.5, true), "droite : remplacement GPU")
        XCTAssertFalse(allowed(true, true, .nan))
    }

    @MainActor
    func testRTI07RegionalInkReceiptInvalidatedOnScroll() {
        let source = PageMarkerSource(experimentalMetal:true)
        let viewport = CGRect(x:0,y:0,width:100,height:100)
        source.setMarkerVisible(true,viewport:viewport)
        let region = CGRect(x:0,y:0,width:256,height:256)
        XCTAssertFalse(source.acknowledgeMetalInk(revision:0,scale:2,native:true,
            coverage:CGRect(x:200,y:200,width:100,height:100)))
        XCTAssertTrue(source.acknowledgeMetalInk(revision:0,scale:2,native:true,coverage:region))
        XCTAssertTrue(source.metalInkExact)
        source.setMarkerVisible(true,viewport:CGRect(x:10,y:10,width:100,height:100))
        XCTAssertTrue(source.metalInkExact)
        source.setMarkerVisible(true,viewport:CGRect(x:400,y:400,width:100,height:100))
        XCTAssertFalse(source.metalInkExact)
        XCTAssertNil(source.metalInkCoverage)
    }

    @MainActor
    func testRTI06StaticPlanePixelOrientationAndAlpha() throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let view = VStack(spacing: 0) {
            Color(red:1,green:0,blue:0).frame(height: 8)
            Color(red:0,green:0,blue:1).frame(height: 8)
        }.frame(width: 16, height: 16)
        let resources = MetalAnnotationResources.shared
        let plane = try XCTUnwrap(resources.staticPlane(view, size: CGSize(width:16,height:16),
            scale:2, opaque:true, device:compositor.device))
        func pixel(_ t: any MTLTexture, x:Int, y:Int) -> [UInt8] {
            var bytes = [UInt8](repeating:0,count:4)
            bytes.withUnsafeMutableBytes { raw in
                if let address = raw.baseAddress {
                    t.getBytes(address,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0)
                }
            }
            return bytes
        }
        let top = pixel(plane.texture,x:8,y:4)
        let bottom = pixel(plane.texture,x:8,y:28)
        XCTAssertGreaterThan(top[2],240)
        XCTAssertLessThan(top[0],15)
        XCTAssertGreaterThan(bottom[0],240)
        XCTAssertLessThan(bottom[2],15)
        let transparent = try XCTUnwrap(resources.staticPlane(Color.clear.frame(width:16,height:16),
            size:CGSize(width:16,height:16),scale:2,opaque:false,device:compositor.device))
        XCTAssertEqual(pixel(transparent.texture,x:8,y:8)[3],0)
        #endif
    }

    @MainActor
    func testRTI06UnifiedPageLayerOrderAndFactorPixels() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let device = compositor.device
        let budget = MarkerSurfaceBudget(limit: 1_048_576)
        let extent = CGRect(x:0,y:0,width:16,height:16)
        func texture(_ color: [UInt8], output: Bool = false) throws -> MetalAnnotationResources.Texture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,
                width:16,height:16,mipmapped:false)
            descriptor.storageMode = .shared
            descriptor.usage = output ? [.renderTarget,.shaderRead] : [.shaderRead]
            let t = try XCTUnwrap(device.makeTexture(descriptor:descriptor))
            let lease = try XCTUnwrap(budget.acquire(max(1024,t.allocatedSize)))
            if !output {
                let pixels = (0..<256).flatMap { _ in color }
                pixels.withUnsafeBytes { raw in
                    if let p = raw.baseAddress {
                        t.replace(region:MTLRegionMake2D(0,0,16,16),mipmapLevel:0,
                                  withBytes:p,bytesPerRow:64)
                    }
                }
            }
            return .init(texture:t,owner:lease)
        }
        let background = try texture([100,150,200,255])
        let ink = try texture([0,0,0,255])
        let front = try texture([0,0,128,128]) // rouge prémultiplié
        let factor = try texture([255,128,64,255])
        let result = try texture([],output:true)
        func pixel(_ x:Int,_ y:Int) -> [UInt8] {
            var bytes = [UInt8](repeating:0,count:4)
            bytes.withUnsafeMutableBytes { raw in
                if let p = raw.baseAddress {
                    result.texture.getBytes(p,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0)
                }
            }
            return bytes
        }
        let first = CGRect(x:0,y:0,width:8,height:16)
        let second = CGRect(x:8,y:0,width:8,height:16)
        let foreground = CGRect(x:0,y:0,width:16,height:8)
        let layers: [MetalAnnotationCompositor.Item] = [
            .init(resource:background,rect:extent),
            .init(resource:ink,rect:first),
            .init(resource:front,rect:foreground)
        ]
        for dark in [false,true] {
            try await compositor.composePage(output:result,size:extent.size,
                clear:MTLClearColorMake(1,1,1,1),items:layers + [
                    .init(resource:factor,rect:second,factorDark:dark),
                    .init(resource:factor,rect:first,factorDark:dark)
                ],stillCurrent:{ true })
            // En haut à gauche, le premier plan rouge recouvre l'encre
            // noire avant Multiply/Screen. En bas, encre et papier seuls.
            let top = pixel(4,4), bottomInk = pixel(4,12), bottomPaper = pixel(12,12)
            XCTAssertEqual(Double(top[2]),dark ? 160 : 32,accuracy:2)
            XCTAssertEqual(Double(bottomInk[2]),dark ? 64 : 0,accuracy:2)
            XCTAssertEqual(Double(bottomPaper[2]),dark ? 214 : 50,accuracy:2)
            XCTAssertEqual(Double(bottomPaper[1]),dark ? 203 : 75,accuracy:2)
            XCTAssertEqual(Double(bottomPaper[0]),dark ? 255 : 100,accuracy:2)
            XCTAssertEqual(top[3],255)
        }
        #endif
    }

    @MainActor
    func testRTI06MarkerInteractionAdmission() {
        let source = PageMarkerSource(experimentalMetal:true)
        XCTAssertFalse(source.liveGestureIsMarker)
        source.setLiveGestureActive(true,marker:true)
        XCTAssertTrue(source.liveGestureIsMarker)
        XCTAssertFalse(source.markerWorkAllowed)
        source.setLiveGestureActive(false)
        XCTAssertFalse(source.liveGestureIsMarker)
        XCTAssertTrue(source.markerWorkAllowed)
        source.setLiveGestureActive(true)
        XCTAssertFalse(source.liveGestureIsMarker)
        XCTAssertFalse(source.markerWorkAllowed)
        source.setLiveGestureActive(false)
        let normal = PageMarkerSource()
        normal.setLiveGestureActive(true,marker:true)
        XCTAssertFalse(normal.liveGestureIsMarker)
        XCTAssertTrue(normal.markerWorkAllowed)
    }

    func testRTI06OpaqueFactorBlendAlgebra() {
        for base in [0.0,0.2,0.5,1.0] {
            for color in [0.0,0.4,1.0] {
                for alpha in [0.0,0.1,0.5,0.85,1.0] {
                    let premultiplied = color*alpha
                    XCTAssertEqual(base*premultiplied+base*(1-alpha),base*(1-alpha+color*alpha),accuracy:1e-12)
                    XCTAssertEqual(premultiplied*(1-base)+base,base+(1-base)*color*alpha,accuracy:1e-12)
                }
            }
        }
    }

    @MainActor
    func testRTI05LayeredSelectionPreviewDoesNotReplaceCanonicalContent() {
        let page = UUID()
        let stroke = GPenTEngine.makeStroke(type:.pen,color:.black,
            samples:[(CGPoint(x:10,y:10),0,3),(CGPoint(x:80,y:10),0.1,3)],created:Date())
        var sel = EditorSelection(pageID:page,strokes:[stroke],boxes:[],images:[],bounds:CGRect(x:0,y:0,width:100,height:40))
        let layers = SelectionLayeredPreview(ink:nil,files:[:],marks:[],dark:false,pageHeight:100)
        sel.layeredPreview = layers
        XCTAssertNil(sel.preview)
        XCTAssertEqual(sel.layeredPreview?.id,layers.id)
        XCTAssertTrue(EditorInkEquality.sameRendering(sel.strokes,[stroke]))
        XCTAssertEqual(sel.pageID,page)
    }

    @MainActor
    func testRTI04R8FactorKernel() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let backend = Metal4FactorBackend.shared else { return }
        let grid = try XCTUnwrap(RenderTileGrid(width:256,height:256))
        let renderer = try XCTUnwrap(LiveStrokeRenderer(grid:grid))
        let a = try XCTUnwrap(LiveStrokePoint(x:40,y:40,radius:12))
        let b = try XCTUnwrap(LiveStrokePoint(x:80,y:40,radius:12))
        _ = try await renderer.update(appending:[a,b],tail:[])
        let coverage = try XCTUnwrap(renderer.coverage(for:.init(x:0,y:0))?.inkLayer(color:SIMD4<Float>(1,1,0,0.5)))
        let surface = try XCTUnwrap(MarkerSharedSurface(device:backend.device,width:256,height:256))
        let packet = try XCTUnwrap(MetalBufferPool.shared.acquire(device:backend.device,bytes:32))
        var color = SIMD4<Float>(1,1,0,0.5)
        var flags = SIMD4<UInt32>(0,0,0,0)
        withUnsafeBytes(of:&color) { if let p = $0.baseAddress { packet.buffer.contents().copyMemory(from:p,byteCount:16) } }
        withUnsafeBytes(of:&flags) { if let p = $0.baseAddress { packet.buffer.contents().advanced(by:16).copyMemory(from:p,byteCount:16) } }
        try await backend.compose([],vectors:[.init(base:nil,output:surface.texture,packet:packet,dark:false,coverage:coverage)])
        var pixel = [UInt16](repeating:0,count:4)
        pixel.withUnsafeMutableBytes { raw in
            if let p = raw.baseAddress { surface.texture.getBytes(p,bytesPerRow:8,from:MTLRegionMake2D(60,40,1,1),mipmapLevel:0) }
        }
        XCTAssertEqual(Float(Float16(bitPattern:pixel[0])),1,accuracy:0.01)
        XCTAssertEqual(Float(Float16(bitPattern:pixel[2])),0.5,accuracy:0.01)
        #endif
    }

    @MainActor
    func testRTI04MarkerEpochChangesOnlyOnNonAppend() {
        let source = PageMarkerSource(experimentalMetal: true)
        func marker(_ y: CGFloat) -> PKStroke {
            GPenTEngine.canonicalMarker(GPenTEngine.makeStroke(type: .monoline,
                color: UIColor.yellow.withAlphaComponent(0.5),
                samples: [(CGPoint(x: 10,y: y),0,8),(CGPoint(x: 80,y: y),0.1,8)],
                created: Date(), calibrate: false))
        }
        let a = marker(20), b = marker(40), c = marker(60)
        source.setDrawing(PKDrawing(strokes: [a]))
        let epoch = source.markerEpoch
        source.setDrawing(PKDrawing(strokes: [a,b]))
        XCTAssertEqual(source.markerEpoch, epoch)
        source.setDrawing(PKDrawing(strokes: [a,b,c]))
        XCTAssertEqual(source.markerEpoch, epoch)
        source.setDrawing(PKDrawing(strokes: [a,c]))
        XCTAssertNotEqual(source.markerEpoch, epoch)
    }

    @MainActor
    func testRTI05ObjectEraseIndexMatchesReference() {
        let strokes = (0..<6).map { i in
            GPenTEngine.makeStroke(type: .monoline, color: UIColor.yellow.withAlphaComponent(0.5),
                samples: [(CGPoint(x: 20, y: 20 + 20*i), 0, 4),
                          (CGPoint(x: 90, y: 20 + 20*i), 0.1, 4)],
                created: Date(), calibrate: false)
        }
        let outside = GPenTEngine.makeStroke(type: .monoline, color: UIColor.yellow.withAlphaComponent(0.5),
            samples: [(CGPoint(x: -160,y: -128),0,4),(CGPoint(x: -100,y: -128),0.1,4)],
            created: Date(), calibrate: false)
        let opaque = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 125,y: 128),0,6),(CGPoint(x: 185,y: 128),0.1,6)],
            created: Date())
        var reference = PKDrawing(strokes: strokes + [outside, opaque])
        let index = InkEraser.ObjectIndex(reference)
        var working = reference
        let contacts = [CGPoint(x: 45,y: 20), CGPoint(x: 45,y: 200),
                        CGPoint(x: 45,y: 80), CGPoint(x: 45,y: 20),
                        CGPoint(x: 45,y: 120), CGPoint(x: -128,y: -128),
                        CGPoint(x: 128,y: 128)]
        for contact in contacts {
            let path = InkEraser.coverage([contact], width: 10)
            let expected = InkEraser.erase(reference, coverage: path, partial: false)
            let actual = index.erase(coverage: path)
            XCTAssertEqual(actual != nil, expected.changed)
            reference = expected.drawing
            if let actual { working = actual }
            XCTAssertTrue(EditorInkEquality.sameRendering(working.strokes, reference.strokes))
        }
    }

    @MainActor
    func testRTI05MetalLassoMixedObjects() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let backend = MetalLassoGeometry.shared else { return }
        let polygon: [CGPoint] = (0..<96).map { i in
            let a = Double(i) * 2 * Double.pi / 96
            return CGPoint(x: 100 + 50*cos(a), y: 100 + 50*sin(a))
        }
        var objects: [UUID: [CGPoint]] = [:]
        for i in 0..<32 {
            objects[UUID()] = InkHitGeometry.rectangle(CGRect(x: 20+i*6, y: 65, width: 20, height: 45),
                rotation: CGFloat(i) * 0.1)
        }
        objects[UUID()] = InkHitGeometry.rectangle(CGRect(x: 0,y: 0,width: 200,height: 200))
        let expected = Set(objects.compactMap { id, corners in
            InkHitGeometry.polygonsOverlap(corners, polygon) ? id : nil
        })
        let actual = await backend.hits(strokes: [], objects: objects, polygon: polygon)
        XCTAssertEqual(try XCTUnwrap(actual).objects, expected)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertLessThan(expected.count, objects.count)
        #endif
    }

    @MainActor
    func testRG141ComposedFallbackIsDeferredUntilInvalidation() throws {
        let source = PageMarkerSource(experimentalMetal: true)
        source.setMarkerVisible(true)
        let marker = GPenTEngine.makeStroke(type: .monoline,
            color: UIColor.yellow.withAlphaComponent(0.35),
            samples: [(CGPoint(x: 20,y: 20),0,8),(CGPoint(x: 80,y: 20),0.1,8)],
            created: Date(), calibrate: false)
        let pen = GPenTEngine.makeStroke(type: .pen,color: .black,
            samples: [(CGPoint(x: 30,y: 60),0,3),(CGPoint(x: 90,y: 60),0.1,3)],created: Date())
        let old = PKDrawing(strokes:[marker])
        let next = PKDrawing(strokes:[marker,pen])
        source.setDrawing(old)
        XCTAssertTrue(source.needsComposite)
        let before = source.writingRevision
        XCTAssertTrue(source.beginMetalAppend(expected:next))
        source.setDrawing(next)
        XCTAssertTrue(source.metalAppendPending)
        XCTAssertNil(source.writingRaster)
        XCTAssertNil(source.writingTiles)
        XCTAssertFalse(source.acknowledgeMetalInk(revision:before,scale:source.metalInkScale,native:false))
        XCTAssertTrue(source.metalAppendPending)
        XCTAssertTrue(source.acknowledgeMetalInk(revision:source.writingRevision,scale:source.metalInkScale,native:false))
        XCTAssertTrue(source.metalInkExact)
        XCTAssertFalse(source.metalAppendPending)
        XCTAssertNil(source.writingRaster)
        XCTAssertNil(source.writingTiles)
        source.invalidateMetalInk()
        XCTAssertFalse(source.metalInkExact)
        XCTAssertTrue(source.writingTiles != nil || source.writingRaster != nil)
    }

    @MainActor
    func testRTI07ExactInkSurvivesOnlyScaleChange() throws {
        let source = PageMarkerSource(experimentalMetal:true)
        source.setMarkerVisible(true)
        let pen = GPenTEngine.makeStroke(type:.pen,color:.black,
            samples:[(CGPoint(x:20,y:20),0,3),(CGPoint(x:100,y:20),0.1,3)],created:Date())
        source.setDrawing(PKDrawing(strokes:[pen]))
        let revision = source.writingRevision
        XCTAssertTrue(source.acknowledgeMetalInk(revision:revision,scale:source.metalInkScale,native:true))
        source.setDisplayScale(3.125)
        XCTAssertTrue(source.metalInkExact)
        XCTAssertEqual(source.writingRevision,revision)
        XCTAssertFalse(source.acknowledgeMetalInk(revision:revision,scale:2,native:true))
        XCTAssertTrue(source.acknowledgeMetalInk(revision:revision,scale:3.125,native:true))
        source.setDrawing(PKDrawing())
        XCTAssertFalse(source.metalInkExact)
    }

    @MainActor
    func testRTI06VectorMarkerFactorsAndHole() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let backend = Metal4FactorBackend.shared, backend.prepareVectorPipelines() else { return }
        let cache = MarkerMetalPageCache()
        let shape = CGMutablePath()
        shape.move(to:CGPoint(x:8,y:8))
        shape.addLines(between:[CGPoint(x:8,y:8),CGPoint(x:48,y:8),CGPoint(x:48,y:48),CGPoint(x:8,y:48)])
        shape.closeSubpath()
        shape.move(to:CGPoint(x:20,y:20))
        shape.addLines(between:[CGPoint(x:20,y:20),CGPoint(x:20,y:36),CGPoint(x:36,y:36),CGPoint(x:36,y:20)])
        shape.closeSubpath()
        let paint = PageMarkerSource.Paint.vector(shape,UIColor.red.withAlphaComponent(0.5).cgColor)
        let id = UUID()
        func scene(_ revision:UInt64,_ dark:Bool)->MarkerMetalScene {
            .init(page:id,size:CGSize(width:64,height:64),scale:1,dark:dark,revision:revision)
        }
        func pixel(_ scene:MarkerMetalScene,_ x:Int,_ y:Int) throws -> [Float] {
            let tiles = try XCTUnwrap(cache.currentTiles(for:scene))
            let texture = try XCTUnwrap(tiles.first).resource.texture
            var raw = [UInt16](repeating:0,count:4)
            raw.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!,bytesPerRow:8,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0) }
            return raw.map { Float(Float16(bitPattern:$0)) }
        }
        cache.schedule(scene:scene(1,false),paints:[paint],appendedFrom:nil,eligible:true,allowsWork:true)
        await cache.awaitIdle()
        XCTAssertEqual(cache.gpuSubmissions,1)
        XCTAssertEqual(try pixel(scene(1,false),12,12)[1],0.5,accuracy:0.002)
        XCTAssertEqual(try pixel(scene(1,false),24,24)[1],1,accuracy:0.002)
        cache.schedule(scene:scene(2,false),paints:[paint,paint],appendedFrom:(1,1),eligible:true,allowsWork:true)
        await cache.awaitIdle()
        XCTAssertEqual(try pixel(scene(2,false),12,12)[1],0.25,accuracy:0.002)
        XCTAssertEqual(cache.gpuSubmissions,2)
        cache.schedule(scene:scene(3,true),paints:[paint],appendedFrom:nil,eligible:true,allowsWork:true)
        await cache.awaitIdle()
        XCTAssertEqual(try pixel(scene(3,true),12,12)[0],0.5,accuracy:0.002)
        XCTAssertEqual(try pixel(scene(3,true),24,24)[0],0,accuracy:0.002)
        cache.suspend()
        #endif
    }

    @MainActor
    func testRTI05PathErasureWithoutMaskTexture() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let device = compositor.device
        let budget = MarkerSurfaceBudget(limit: 4*1024*1024)
        func resource(_ usage: MTLTextureUsage) throws -> MetalAnnotationResources.Texture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:64,height:64,mipmapped:false)
            d.storageMode = .shared; d.usage = usage
            let t = try XCTUnwrap(device.makeTexture(descriptor:d))
            let lease = try XCTUnwrap(budget.acquire(max(64*64*4,t.allocatedSize)))
            return .init(texture:t,owner:lease)
        }
        let input = try resource(.shaderRead)
        let output = try resource([.renderTarget,.shaderRead])
        let bytes = [UInt8](repeating:255,count:64*64*4)
        bytes.withUnsafeBytes { input.texture.replace(region:MTLRegionMake2D(0,0,64,64),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:64*4) }
        let page = CGRect(x:0,y:0,width:64,height:64)
        let path = CGPath(ellipseIn:CGRect(x:16,y:16,width:32,height:32),transform:nil)
        let mask = try XCTUnwrap(MetalAnnotationResources.shared.erasureGeometry(path,page:page,scale:1,device:device))
        XCTAssertLessThan(mask.0.bytes,64*64)
        try await compositor.composeInkTiles([.init(output:output,inputs:[input],pathErasure:mask)],stillCurrent:{true})
        func alpha(_ x:Int,_ y:Int) -> UInt8 {
            var px = [UInt8](repeating:0,count:4)
            px.withUnsafeMutableBytes { output.texture.getBytes($0.baseAddress!,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0) }
            return px[3]
        }
        XCTAssertEqual(alpha(32,32),0)
        XCTAssertEqual(alpha(2,2),255)
        #endif
    }

    @MainActor
    func testRG142ThumbnailBudgetAndLiveCadence() {
        let rect = CGRect(x:0,y:0,width:900,height:50_000)
        let scale = PageInkRaster.effectiveResolution(rect:rect,scale:0.9,pixelBudget:2_000_000)!
        XCTAssertLessThanOrEqual(rect.width*rect.height*scale*scale,2_000_001)
        XCTAssertLessThanOrEqual(rect.height*scale,4096.0001)
        XCTAssertEqual(PageInkRaster.effectiveResolution(rect:CGRect(x:0,y:0,width:595,height:842),
            scale:0.9,pixelBudget:2_000_000),0.9)
        XCTAssertTrue(LiveStrokeCadence.shouldOfferImmediately(now:1,last:nil,displayFPS:120))
        XCTAssertFalse(LiveStrokeCadence.shouldOfferImmediately(now:1.004,last:1,displayFPS:120))
        XCTAssertTrue(LiveStrokeCadence.shouldOfferImmediately(now:1.009,last:1,displayFPS:120))
        XCTAssertFalse(LiveStrokeCadence.shouldOfferImmediately(now:1.009,last:1,displayFPS:60))
        XCTAssertTrue(LiveStrokeCadence.shouldOfferImmediately(now:1.017,last:1,displayFPS:60))
    }

    @MainActor
    func testRTI07SignedThumbnailReduction() async throws {
        let plan = try XCTUnwrap(InkThumbnailReductionPlan(keys:[.init(x:-1,y:0),.init(x:1,y:1)],scale:4))
        XCTAssertEqual(plan.divisor,8)
        XCTAssertEqual(plan.width,192)
        XCTAssertEqual(plan.rect,CGRect(x:-128,y:0,width:384,height:256))
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared,
              let reducer = MetalInkThumbnailReducer.shared else { return }
        let budget = MarkerSurfaceBudget(limit: 8*1024*1024)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:512,height:512,mipmapped:false)
        descriptor.storageMode = .shared; descriptor.usage = .shaderRead
        func tile(_ key:RenderTile,_ bgra:[UInt8]) throws -> MetalInkPageCache.Tile {
            let texture = try XCTUnwrap(compositor.device.makeTexture(descriptor:descriptor))
            let lease = try XCTUnwrap(budget.acquire(max(512*512*4,texture.allocatedSize)))
            var bytes = [UInt8](repeating:0,count:512*512*4)
            for i in stride(from:0,to:bytes.count,by:4) {
                for j in 0..<4 { bytes[i+j] = bgra[j] }
            }
            bytes.withUnsafeBytes { texture.replace(region:MTLRegionMake2D(0,0,512,512),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:512*4) }
            return .init(key:key,rect:CGRect(x:key.x*128,y:key.y*128,width:128,height:128),
                         resource:.init(texture:texture,owner:lease))
        }
        let snapshot = MetalInkPageCache.Snapshot(scene:.init(scale:4,size:CGSize(width:512,height:512),revision:1),
            tiles:[try tile(.init(x:-1,y:0),[0,0,255,255]),try tile(.init(x:1,y:1),[255,0,0,255])])
        let rendered = await reducer.render(snapshot,stillCurrent:{true})
        let result = try XCTUnwrap(rendered)
        XCTAssertEqual(result.rect,plan.rect)
        let cg = try XCTUnwrap(result.image.cgImage)
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        func px(_ x:Int,_ y:Int)->[UInt8] {
            let i=y*cg.bytesPerRow+x*4
            return Array(data[i..<i+4])
        }
        XCTAssertEqual(px(20,20),[0,0,255,255])
        XCTAssertEqual(px(150,90),[255,0,0,255])
        XCTAssertEqual(px(90,20),[0,0,0,0])
        // Regression : une tuile adoptée par le cache RTI-03 est une
        // texture linéaire issue d'un buffer, pas une texture autonome.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size:CGSize(width:512,height:512),format:format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x:0,y:0,width:512,height:512))
        }
        let linear = try XCTUnwrap(MetalAnnotationResources.shared.ink(image,device:compositor.device))
        XCTAssertNotNil(linear.texture.buffer)
        let adopted = MetalInkPageCache.Snapshot(scene:snapshot.scene,
            tiles:[.init(key:.init(x:0,y:0),rect:CGRect(x:0,y:0,width:128,height:128),resource:linear)])
        let reducedLinear = await reducer.render(adopted,stillCurrent:{true})
        XCTAssertNotNil(reducedLinear)
        let partial = MetalInkPageCache.Snapshot(scene:snapshot.scene,tiles:adopted.tiles,
            coverage:CGRect(x:0,y:0,width:128,height:128))
        let refused = await reducer.render(partial,stillCurrent:{true})
        XCTAssertNil(refused)
        #endif
    }

    @MainActor
    func testRTI03FinalCoverageSubtileTransfer() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let grid = try XCTUnwrap(RenderTileGrid(width: 512,height: 512))
        let renderer = try XCTUnwrap(LiveStrokeRenderer(grid: grid, storageMode: .shared,smoothCurves: true))
        let a = try XCTUnwrap(LiveStrokePoint(x: 240,y: 100,radius: 4))
        let b = try XCTUnwrap(LiveStrokePoint(x: 260,y: 100,radius: 4))
        let c = try XCTUnwrap(LiveStrokePoint(x: 290,y: 120,radius: 4))
        _ = try await renderer.update(appending: [a],tail: [b])
        _ = try await renderer.update(appending: [b,c],tail: [])
        XCTAssertEqual(renderer.settledCount,3)
        var layers: [RenderTile: [MetalAnnotationResources.Texture]] = [:]
        let color = SIMD4<Float>(1,0,0,1)
        for key in renderer.visibleTiles {
            let placement = try XCTUnwrap(LiveStrokeCacheTransfer.placement(origin: .zero,local: key))
            let coverage = try XCTUnwrap(renderer.coverage(for: key))
            let resource = try XCTUnwrap(coverage.inkLayer(color: color,tilePlacement: placement.rect))
            XCTAssertTrue(resource.texture === coverage.texture)
            layers[placement.tile,default: []].append(resource)
        }
        renderer.reset() // les leases des ressources transférées survivent
        let cache = try XCTUnwrap(MetalInkTileCache(storageMode: .shared))
        let scene = UUID()
        let key = RenderTile(x:0,y:0)
        let snapshot = try await cache.update(.init(scene:scene,layers:layers))
        let output = try XCTUnwrap(snapshot.textures[key]).texture
        XCTAssertTrue(output.device === compositor.device)
        func pixel(_ x: Int,_ y: Int) -> [UInt8] {
            var bytes = [UInt8](repeating:0,count:4)
            bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:4,
                from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0) }
            return bytes
        }
        XCTAssertEqual(pixel(240,100),[0,0,255,255])
        XCTAssertGreaterThan(pixel(290,120)[3],0)
        XCTAssertEqual(pixel(10,10),[0,0,0,0])
        let empty = RenderTile(x:1,y:0)
        let blank = try await cache.update(scene: UUID(),identities:[empty:[UUID()]]) { _,_ in [] }
        let blankTexture = try XCTUnwrap(blank.textures[empty]).texture
        var transparent = [UInt8](repeating:255,count:4)
        transparent.withUnsafeMutableBytes { blankTexture.getBytes($0.baseAddress!,bytesPerRow:4,
            from:MTLRegionMake2D(0,0,1,1),mipmapLevel:0) }
        XCTAssertEqual(transparent,[0,0,0,0])
        #endif
    }

    @MainActor
    func testRTI05MetalLassoMatchesReference() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let backend = MetalLassoGeometry.shared else { return }
        let polygon: [CGPoint] = (0..<80).map { i in
            let a = Double(i) * 2 * Double.pi / 80
            return CGPoint(x: 100 + 50 * cos(a), y: 100 + 50 * sin(a))
        }
        let strokes = (0..<32).map { i in
            let y = CGFloat(45 + i * 4)
            let x: CGFloat = i.isMultiple(of: 3) ? 148 : 80
            let samples: [(CGPoint, TimeInterval, CGFloat)] = (0..<8).map { j in
                (CGPoint(x: x + CGFloat(j) * 8, y: y), Double(j)*0.01, 4)
            }
            return GPenTEngine.makeStroke(type: .pen, color: .black, samples: samples, created: Date())
        }
        let bounds = GPenTMath.bounds(polygon)
        var expected: Set<Int> = []
        for (i,s) in strokes.enumerated() where s.renderBounds.intersects(bounds) {
            let t = s.transform
            let scale = max(hypot(t.a,t.b),hypot(t.c,t.d))
            let points = s.path.map { $0.location.applying(t) }
            let radii = s.path.map { max($0.size.width,$0.size.height)*scale/2 }
            if InkHitGeometry.touches(points,radii:radii,polygon:polygon) { expected.insert(i) }
        }
        let actual = await backend.hits(strokes:strokes,polygon:polygon)
        XCTAssertEqual(try XCTUnwrap(actual),expected)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertLessThan(expected.count,strokes.count)
        #endif
    }

    @MainActor
    func testRTI05PersistentMaskGeometry() throws {
        let path = CGMutablePath()
        path.addRect(CGRect(x: -5,y: -5,width: 25,height: 25))
        let edges = try XCTUnwrap(PersistentMaskEdges.make(path, rect: CGRect(x: -5,y: -5,width: 30,height: 30),scale: 2))
        XCTAssertEqual(edges.count,4)
        XCTAssertNil(PersistentMaskEdges.make(path,rect: CGRect(x: 0,y: 0,width: 30,height: 30),scale: 0))
    }

    @MainActor
    func testRTI05PersistentMaskDoesNotEraseUnderlyingStroke() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        let rect = CGRect(x: 0,y: 0,width: 64,height: 64)
        func image(_ color: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: rect.size,format:format).image { context in
                context.cgContext.setFillColor(color.cgColor); context.cgContext.fill(rect)
            }
        }
        let manager = MetalAnnotationResources.shared
        let blue = try XCTUnwrap(manager.ink(image(.blue),device:compositor.device))
        let red = try XCTUnwrap(manager.ink(image(.red),device:compositor.device))
        let mask = CGMutablePath()
        mask.move(to: CGPoint(x: 0,y: 0))
        mask.addLines(between: [CGPoint(x: 0,y: 0),CGPoint(x: 32,y: 0),CGPoint(x: 32,y: 64),CGPoint(x: 0,y: 64)])
        mask.closeSubpath()
        // Trou d'orientation inverse : les pixels dessous doivent rester visibles.
        mask.move(to: CGPoint(x: 8,y: 8))
        mask.addLines(between: [CGPoint(x: 8,y: 8),CGPoint(x: 8,y: 24),CGPoint(x: 24,y: 24),CGPoint(x: 24,y: 8)])
        mask.closeSubpath()
        let clipped = try XCTUnwrap(manager.persistentlyMasked(red,path:mask,rect:rect,scale:1,device:compositor.device))
        let cache = try XCTUnwrap(MetalInkTileCache(edge:64,storageMode:.shared))
        let key = RenderTile(x:0,y:0)
        let result = try await cache.update(.init(scene:UUID(),layers:[key:[blue,clipped]]))
        let texture = try XCTUnwrap(result.textures[key]).texture
        func pixel(_ x: Int, _ y: Int = 32) -> [UInt8] {
            var bytes = [UInt8](repeating:0,count:4)
            bytes.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0) }
            return bytes
        }
        XCTAssertEqual(pixel(16),[0,0,255,255])
        XCTAssertEqual(pixel(48),[255,0,0,255])
        XCTAssertEqual(pixel(16,16),[255,0,0,255])
        #endif
    }

    @MainActor
    func testRTI03AdoptExactRasterWithoutComposition() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let edge = 64
        let budget = MarkerSurfaceBudget(limit:4*1024*1024)
        let cache = try XCTUnwrap(MetalInkTileCache(edge:edge,budget:budget))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,
            width:edge,height:edge,mipmapped:false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let texture = try XCTUnwrap(compositor.device.makeTexture(descriptor:descriptor))
        let lease = try XCTUnwrap(budget.acquire(max(edge*edge*4,texture.allocatedSize)))
        let bytes = [UInt8](repeating:255,count:edge*edge*4)
        bytes.withUnsafeBytes { raw in
            if let p = raw.baseAddress {
                texture.replace(region:MTLRegionMake2D(0,0,edge,edge),mipmapLevel:0,withBytes:p,bytesPerRow:edge*4)
            }
        }
        let resource = MetalAnnotationResources.Texture(texture:texture,owner:lease)
        let key = RenderTile(x:0,y:0), scene = UUID(), one = UUID(), two = UUID()
        let first = try await cache.update(scene:scene,identities:[key:[one]],adoptCompleteRaster:true) { _,_ in [resource] }
        XCTAssertTrue(first.textures[key] === resource)
        XCTAssertEqual(cache.adoptedTiles,1)
        XCTAssertEqual(cache.submissions,0)
        let second = try await cache.update(scene:scene,identities:[key:[one,two]],adoptCompleteRaster:true) { _,_ in [resource] }
        XCTAssertFalse(second.textures[key] === resource)
        XCTAssertEqual(cache.submissions,1)
        XCTAssertEqual(cache.adoptedTiles,1)
        #endif
    }

    @MainActor
    func testRTI03LazySourceOnlyLoadsChangedTiles() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4),
              device.hasUnifiedMemory,
              let compositor = MetalAnnotationCompositor.shared else { return }
        let edge = 64
        let budget = MarkerSurfaceBudget(limit: 4 * 1024 * 1024)
        let cache = try XCTUnwrap(MetalInkTileCache(edge: edge, budget: budget))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: edge, height: edge, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let texture = try XCTUnwrap(compositor.device.makeTexture(descriptor: descriptor))
        let lease = try XCTUnwrap(budget.acquire(max(edge * edge * 4, texture.allocatedSize)))
        let bytes = [UInt8](repeating: 255, count: edge * edge * 4)
        bytes.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, edge, edge), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: edge * 4)
        }
        let resource = MetalAnnotationResources.Texture(texture: texture, owner: lease)
        let a = RenderTile(x: 0, y: 0), b = RenderTile(x: 1, y: 0)
        let scene = UUID(), one = UUID(), two = UUID(), three = UUID()
        var loaded: [RenderTile: Int] = [:]
        let first = try await cache.update(scene: scene, identities: [a: [one], b: [two]]) { tile, offset in
            loaded[tile] = offset
            return [resource]
        }
        XCTAssertEqual(loaded, [a: 0, b: 0])
        loaded.removeAll()
        let next = try await cache.update(scene: scene, identities: [a: [one, three], b: [two]]) { tile, offset in
            loaded[tile] = offset
            return [resource]
        }
        XCTAssertEqual(loaded, [a: 1])
        XCTAssertTrue(first.textures[b]?.texture === next.textures[b]?.texture)
        loaded.removeAll()
        _ = try await cache.update(scene: scene, identities: [a: [three], b: [two]]) { tile, offset in
            loaded[tile] = offset
            return [resource]
        }
        XCTAssertEqual(loaded, [a: 0])
        #endif
    }

    @MainActor
    func testRG140SmoothLiveStrokeAndCadence() throws {
        let grid = try XCTUnwrap(RenderTileGrid(width: 256, height: 256))
        let controls = try [(20, 20, 2), (60, 75, 4), (100, 25, 3), (150, 90, 6), (210, 40, 2)].map {
            try XCTUnwrap(LiveStrokePoint(x: Float($0.0), y: Float($0.1), radius: Float($0.2)))
        }
        var incremental = LiveStrokePlan(grid: grid, smoothCurves: true)
        let initial = try XCTUnwrap(incremental.update(appending: [controls[0]], tail: Array(controls[1...2])))
        XCTAssertTrue(initial.allSatisfy { $0.append.isEmpty })
        let first = try XCTUnwrap(incremental.update(appending: Array(controls[1...2]), tail: [controls[3]]))
        let second = try XCTUnwrap(incremental.update(appending: [controls[3]], tail: [controls[4]]))
        var reference = LiveStrokePlan(grid: grid, smoothCurves: true)
        let whole = try XCTUnwrap(reference.update(appending: Array(controls.prefix(4)), tail: [controls[4]]))
        XCTAssertEqual(first.flatMap(\.append) + second.flatMap(\.append), whole.flatMap(\.append))
        XCTAssertEqual(second.flatMap(\.tail), whole.flatMap(\.tail))
        XCTAssertGreaterThan(whole.flatMap(\.append).count, 2)
        XCTAssertEqual(whole.flatMap(\.append).first?.start, controls[0].value)
        XCTAssertEqual(whole.flatMap(\.tail).last?.end, controls[4].value)
        let segments = whole.flatMap(\.append) + whole.flatMap(\.tail)
        XCTAssertTrue(zip(segments, segments.dropFirst()).allSatisfy { $0.0.end == $0.1.start })
        XCTAssertEqual(incremental.update(appending: [], tail: [controls[4]]), [])
        XCTAssertEqual(LiveStrokeCadence.preferredFPS(metal: true, profileFPS: 60, displayFPS: 120), 120)
        XCTAssertEqual(LiveStrokeCadence.preferredFPS(metal: true, profileFPS: 120, displayFPS: 60), 60)
        XCTAssertEqual(LiveStrokeCadence.preferredFPS(metal: false, profileFPS: 60, displayFPS: 120), 60)
    }

    @MainActor
    func testRG140CurvedGPUIncrementalPixels() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4),
              device.hasUnifiedMemory else { return }
        let grid = try XCTUnwrap(RenderTileGrid(width: 256, height: 256))
        let budget = MarkerSurfaceBudget(limit: 16 * 1024 * 1024)
        let incremental = try XCTUnwrap(LiveStrokeRenderer(grid: grid, budget: budget,
            storageMode: .shared, smoothCurves: true))
        let reference = try XCTUnwrap(LiveStrokeRenderer(grid: grid, budget: budget,
            storageMode: .shared, smoothCurves: true))
        let points = try [(20, 20, 2), (60, 75, 4), (100, 25, 3), (150, 90, 6), (210, 40, 2)].map {
            try XCTUnwrap(LiveStrokePoint(x: Float($0.0), y: Float($0.1), radius: Float($0.2)))
        }
        _ = try await incremental.update(appending: [points[0]], tail: Array(points[1...2]))
        _ = try await incremental.update(appending: Array(points[1...2]), tail: [points[3]])
        _ = try await incremental.update(appending: [points[3]], tail: [points[4]])
        _ = try await reference.update(appending: Array(points.prefix(4)), tail: [points[4]])
        func pixels(_ renderer: LiveStrokeRenderer) throws -> [UInt8] {
            let texture = try XCTUnwrap(renderer.coverage(for: .init(x: 0, y: 0))).texture
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height)
            bytes.withUnsafeMutableBytes { raw in
                texture.getBytes(raw.baseAddress!, bytesPerRow: texture.width,
                    from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
            return bytes
        }
        let result = try pixels(incremental)
        XCTAssertEqual(result, try pixels(reference))
        XCTAssertTrue(result.contains(255))
        XCTAssertTrue(result.contains { $0 > 0 && $0 < 255 })
        #endif
    }

    @MainActor
    func testRTI02LiveDrawableCrop() throws {
        let grid = try XCTUnwrap(RenderTileGrid(width: 2048, height: 2048, edge: 256))
        let crop = try XCTUnwrap(LiveStrokePresentationCrop.rect(for: [.init(x: 2, y: 3)], grid: grid, previous: nil))
        XCTAssertEqual(crop, CGRect(x: 256, y: 512, width: 768, height: 768))
        XCTAssertEqual(LiveStrokePresentationCrop.rect(for: [.init(x: 3, y: 3)], grid: grid, previous: crop), crop)
        let expanded = try XCTUnwrap(LiveStrokePresentationCrop.rect(for: [.init(x: 2, y: 3), .init(x: 7, y: 3)], grid: grid, previous: crop))
        XCTAssertTrue(expanded.contains(crop))
        XCTAssertEqual(expanded.maxX, 2048)
        XCTAssertEqual(LiveStrokePresentationCrop.rect(for: [], grid: grid, previous: expanded), expanded)
        XCTAssertNil(LiveStrokePresentationCrop.rect(for: [.init(x: -1, y: 0)], grid: grid, previous: expanded))
    }

    @MainActor
    func testRTI03InkTilePlanExactChanges() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let left = RenderTile(x: -1, y: 0), right = RenderTile(x: 0, y: 0)
        let previous = [left: [a], right: [b]]
        let updated = try XCTUnwrap(InkTileCachePlan.diff(previous: previous,
            next: [left: [a, c], right: [b]], sameScene: true))
        XCTAssertEqual(updated.changes, [.init(tile: left, action: .append(from: 1)),
                                         .init(tile: right, action: .keep)])
        let erased = try XCTUnwrap(InkTileCachePlan.diff(previous: [left: [a,c], right: [b]],
            next: [left: [c]], sameScene: true))
        XCTAssertEqual(erased.changes, [.init(tile: left, action: .rebuild)])
        XCTAssertEqual(erased.removed, [right])
        XCTAssertTrue(try XCTUnwrap(InkTileCachePlan.diff(previous: previous, next: previous,
            sameScene: false)).changes.allSatisfy { $0.action == .rebuild })
        XCTAssertNil(InkTileCachePlan.diff(previous: previous, next: [left: []], sameScene: true))
    }

    @MainActor
    func testRTI03GPUInkTileAppendMatchesRebuild() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4),
              device.hasUnifiedMemory else { return }
        let edge = 64
        let budget = MarkerSurfaceBudget(limit: 16 * 1024 * 1024)
        let cache = try XCTUnwrap(MetalInkTileCache(edge: edge, budget: budget, storageMode: .shared))
        let rebuilt = try XCTUnwrap(MetalInkTileCache(edge: edge, budget: budget, storageMode: .shared))
        func layer(_ bgra: [UInt8]) throws -> MetalAnnotationResources.Texture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                 width: edge, height: edge, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = .shaderRead
            let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
            let lease = try XCTUnwrap(budget.acquire(max(edge * edge * 4, texture.allocatedSize)))
            let bytes = (0..<(edge * edge)).flatMap { _ in bgra }
            bytes.withUnsafeBytes { raw in
                texture.replace(region: MTLRegionMake2D(0, 0, edge, edge), mipmapLevel: 0,
                                withBytes: raw.baseAddress!, bytesPerRow: edge * 4)
            }
            return MetalAnnotationResources.Texture(texture: texture, owner: lease)
        }
        func pixel(_ resource: MetalAnnotationResources.Texture) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            bytes.withUnsafeMutableBytes { raw in
                resource.texture.getBytes(raw.baseAddress!, bytesPerRow: 4,
                    from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
            }
            return bytes
        }
        let red = try layer([0,0,255,255])
        let translucentBlue = try layer([128,0,0,128])
        let green = try layer([0,255,0,255])
        let left = RenderTile(x: -1, y: 0), right = RenderTile(x: 0, y: 0)
        let scene = UUID()
        let initial = MetalInkTileCache.Request(scene: scene, layers: [left: [red], right: [green]])
        let first = try await cache.update(initial)
        let unchanged = try XCTUnwrap(first.textures[right])
        let appended = MetalInkTileCache.Request(scene: scene, layers: [left: [red, translucentBlue], right: [green]])
        XCTAssertNil(cache.snapshot(matching: appended))
        let second = try await cache.update(appended)
        XCTAssertTrue(unchanged === second.textures[right])
        XCTAssertEqual(cache.appendedTiles, 1)
        XCTAssertEqual(cache.composedTiles, 3)
        let reference = try await rebuilt.update(appended)
        let actual = pixel(try XCTUnwrap(second.textures[left]))
        let expected = pixel(try XCTUnwrap(reference.textures[left]))
        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual, [128,0,127,255])
        // Liaison RTI-02 -> RTI-03 sans copie de la couverture ni
        // colorisation CPU. Le cache ne reçoit que le préfixe stabilisé.
        let grid = try XCTUnwrap(RenderTileGrid(width: edge, height: edge, edge: edge))
        let live = try XCTUnwrap(LiveStrokeRenderer(grid: grid, budget: budget))
        let center = try XCTUnwrap(LiveStrokePoint(x: 32, y: 32, radius: 8))
        _ = try await live.update(appending: [center], tail: [])
        let coverage = try XCTUnwrap(live.settledCoverage(for: right))
        let ink = try XCTUnwrap(coverage.inkLayer(color: SIMD4(1, 0, 0, 1)))
        XCTAssertTrue(ink.texture === coverage.texture)
        let handoff = MetalInkTileCache.Request(scene: UUID(), layers: [right: [ink]])
        let colored = try await rebuilt.update(handoff)
        XCTAssertEqual(pixel(try XCTUnwrap(colored.textures[right])), [0,0,255,255])
        live.reset()
        XCTAssertEqual(pixel(try XCTUnwrap(colored.textures[right])), [0,0,255,255])
        let count = cache.submissions
        _ = try await cache.update(appended)
        XCTAssertEqual(cache.submissions, count)
        let erased = MetalInkTileCache.Request(scene: scene, layers: [left: [translucentBlue]])
        let after = try await cache.update(erased)
        XCTAssertNil(after.textures[right])
        XCTAssertEqual(pixel(try XCTUnwrap(after.textures[left])), [128,0,0,128])
        XCTAssertNil(cache.snapshot(matching: appended))
        // Refus de budget : conserver la dernière révision exacte sans
        // publier le résultat partiel ni faire d'allocation non bornée.
        let priorLimit = budget.limit
        budget.setLimit(0)
        do {
            _ = try await cache.update(appended)
            XCTFail("Un nouveau résultat doit être refusé sans budget")
        } catch MetalInkTileCache.Failure.budget {
            XCTAssertNotNil(cache.snapshot(matching: erased))
            XCTAssertNil(cache.snapshot(matching: appended))
        }
        budget.setLimit(priorLimit)
        cache.reset()
        XCTAssertNil(cache.snapshot(matching: erased))
        // Le snapshot externe maintient les textures jusqu'à sa libération.
        XCTAssertEqual(pixel(try XCTUnwrap(after.textures[left])), [128,0,0,128])
        #else
        XCTAssertEqual(InkTileCachePlan.maxTiles, 40)
        #endif
    }

    @MainActor
    func testRTI02LiveStrokeSparsePlan() throws {
        var plan = LiveStrokePlan(grid: try XCTUnwrap(RenderTileGrid(width: 384, height: 128, edge: 128)))
        let a = try XCTUnwrap(LiveStrokePoint(x: 20, y: 30, radius: 5))
        let b = try XCTUnwrap(LiveStrokePoint(x: 150, y: 30, radius: 5))
        let c = try XCTUnwrap(LiveStrokePoint(x: 180, y: 30, radius: 5))
        let d = try XCTUnwrap(LiveStrokePoint(x: 180, y: 65, radius: 7))
        let initial = try XCTUnwrap(plan.update(appending: [a], tail: [b]))
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(initial[0].append.count, 1)
        XCTAssertEqual(initial[1].append.count, 0)
        XCTAssertTrue(try XCTUnwrap(plan.update(appending: [], tail: [b])).isEmpty)
        let promoted = try XCTUnwrap(plan.update(appending: [b], tail: [c]))
        XCTAssertTrue(promoted.allSatisfy { $0.append.count == 1 })
        let tail = try XCTUnwrap(plan.update(appending: [], tail: [d]))
        XCTAssertEqual(tail.map(\.tile), [RenderTile(x: 1, y: 0)])
        XCTAssertTrue(tail[0].append.isEmpty)
        let removed = try XCTUnwrap(plan.update(appending: [], tail: []))
        XCTAssertTrue(removed.allSatisfy { $0.append.isEmpty && $0.tail.isEmpty })
        XCTAssertEqual(plan.settledCount, 2)
        XCTAssertNil(plan.update(appending: [], tail: Array(repeating: a, count: 65)))
        XCTAssertEqual(plan.lastStable, b)
    }

    @MainActor
    func testRTI02FeedCoalescesWhileGPUIsBusy() throws {
        var feed = LiveStrokeFeed()
        let a = try XCTUnwrap(LiveStrokePoint(x: 10, y: 10, radius: 2))
        let b = try XCTUnwrap(LiveStrokePoint(x: 20, y: 10, radius: 2))
        let c = try XCTUnwrap(LiveStrokePoint(x: 30, y: 10, radius: 2))
        let d = try XCTUnwrap(LiveStrokePoint(x: 40, y: 10, radius: 2))
        XCTAssertTrue(feed.offer(appending: [a], tail: [b]))
        let first = try XCTUnwrap(feed.begin())
        XCTAssertTrue(feed.offer(appending: [b], tail: [c]))
        XCTAssertTrue(feed.offer(appending: [c], tail: [d]))
        XCTAssertNil(feed.begin(), "une seule commande en vol")
        XCTAssertTrue(feed.complete(first, succeeded: true))
        let next = try XCTUnwrap(feed.begin())
        XCTAssertEqual(next.settled, [b, c])
        XCTAssertEqual(next.tail, [d])
        XCTAssertFalse(feed.complete(first, succeeded: true), "reçu obsolète")
        XCTAssertTrue(feed.complete(next, succeeded: true))
        XCTAssertEqual(feed.confirmedCount, 3)
        XCTAssertFalse(feed.hasWork)
        XCTAssertTrue(feed.offer(appending: [], tail: []))
        let removal = try XCTUnwrap(feed.begin())
        feed.reset()
        XCTAssertFalse(feed.complete(removal, succeeded: true))
        XCTAssertEqual(feed.confirmedCount, 0)
        XCTAssertTrue(feed.offer(appending: [d], tail: []))
        let failed = try XCTUnwrap(feed.begin())
        XCTAssertFalse(feed.complete(failed, succeeded: false))
        XCTAssertTrue(feed.failed)
        XCTAssertFalse(feed.hasWork)
        XCTAssertFalse(feed.offer(appending: [a], tail: []))
    }

    @MainActor
    func testRTI02IncrementalGPUCoverageAndTailRemoval() async throws {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4),
              device.hasUnifiedMemory else { return }
        let grid = try XCTUnwrap(RenderTileGrid(width: 256, height: 128, edge: 128))
        let budget = MarkerSurfaceBudget(limit: 16 * 1024 * 1024)
        let incremental = try XCTUnwrap(LiveStrokeRenderer(grid: grid, budget: budget, storageMode: .shared))
        let reference = try XCTUnwrap(LiveStrokeRenderer(grid: grid, budget: budget, storageMode: .shared))
        let a = try XCTUnwrap(LiveStrokePoint(x: 15, y: 30, radius: 5))
        let b = try XCTUnwrap(LiveStrokePoint(x: 140, y: 30, radius: 5))
        let c = try XCTUnwrap(LiveStrokePoint(x: 180, y: 30, radius: 8))
        let d = try XCTUnwrap(LiveStrokePoint(x: 140, y: 75, radius: 6))
        let left = RenderTile(x: 0, y: 0), right = RenderTile(x: 1, y: 0)

        func bytes(_ renderer: LiveStrokeRenderer, key: RenderTile) throws -> [UInt8] {
            let coverage = try XCTUnwrap(renderer.coverage(for: key))
            let texture = coverage.texture
            var result = [UInt8](repeating: 0, count: texture.width * texture.height)
            result.withUnsafeMutableBytes { raw in
                texture.getBytes(raw.baseAddress!, bytesPerRow: texture.width,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
            return result
        }
        _ = try await incremental.update(appending: [a], tail: [b, c])
        _ = try await incremental.update(appending: [b], tail: [c])
        let first = try bytes(incremental, key: right)
        XCTAssertGreaterThan(first[30 * 128 + 50], 200)
        let submissions = incremental.submissions
        let unchanged = try await incremental.update(appending: [], tail: [c])
        XCTAssertTrue(unchanged.isEmpty)
        XCTAssertEqual(incremental.submissions, submissions)
        let unchangedLeft = try XCTUnwrap(incremental.coverage(for: left))
        let changed = try await incremental.update(appending: [], tail: [d])
        XCTAssertEqual(changed, [right])
        let retainedLeft = try XCTUnwrap(incremental.coverage(for: left))
        XCTAssertTrue(unchangedLeft.texture === retainedLeft.texture)
        let second = try bytes(incremental, key: right)
        XCTAssertEqual(second[30 * 128 + 50], 0, "ancienne queue effacée")
        XCTAssertGreaterThan(second[65 * 128 + 12], 200)
        _ = try await reference.update(appending: [a, b], tail: [d])
        for key in [left, right] {
            let expected = try bytes(reference, key: key)
            let actual = try bytes(incremental, key: key)
            XCTAssertEqual(actual, expected)
        }
        let beforeRemoval = incremental.submissions
        _ = try await incremental.update(appending: [], tail: [])
        XCTAssertEqual(incremental.submissions, beforeRemoval, "réafficher le préfixe sans GPU")
        let remaining = try bytes(incremental, key: right)
        XCTAssertEqual(remaining[65 * 128 + 12], 0)
        incremental.reset()
        XCTAssertNil(incremental.coverage(for: right))
        XCTAssertEqual(incremental.settledCount, 0)
        #else
        // Le contrat de planification est couvert sur simulateur par le
        // test ci-dessus ; les pixels Metal 4 nécessitent un appareil.
        XCTAssertEqual(MemoryLayout<LiveStrokeSegment>.stride, 32)
        #endif
    }

    @MainActor
    func testM06PoolDoesNotRecycleLiveBufferAndReusesReleasedStorage() throws {
        #if targetEnvironment(simulator)
        let budget = MarkerSurfaceBudget(limit: 100)
        var lease: MarkerSurfaceBudget.Lease? = try XCTUnwrap(budget.acquire(80))
        budget.setLimit(40)
        XCTAssertEqual(lease?.bytes, 80)
        XCTAssertNil(budget.acquire(1))
        lease = nil
        XCTAssertEqual(budget.bytes, 0)
        XCTAssertNotNil(budget.acquire(40))
        #else
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let pool = MetalBufferPool()
        pool.setIdleLimit(16_384)
        defer { pool.setIdleLimit(0) }
        var first: MetalBufferPool.Allocation? = try XCTUnwrap(pool.acquire(device: device, bytes: 4096))
        let firstID = ObjectIdentifier(try XCTUnwrap(first).buffer)
        let second = try XCTUnwrap(pool.acquire(device: device, bytes: 4096))
        XCTAssertNotEqual(firstID, ObjectIdentifier(second.buffer))
        XCTAssertEqual(pool.reuseCount, 0)
        first = nil
        let reused = try XCTUnwrap(pool.acquire(device: device, bytes: 4096))
        XCTAssertEqual(ObjectIdentifier(reused.buffer), firstID)
        XCTAssertEqual(pool.reuseCount, 1)
        withExtendedLifetime(second) {}
        #endif
    }

    @MainActor
    func testM06GlobalAdmissionStopsBeforeSubmissionOnContact() async throws {
        let scheduler = RenderEnergyScheduler()
        let permit = try await scheduler.acquire(.maintenance)
        XCTAssertTrue(scheduler.maySubmit(permit))
        let interaction = UUID()
        scheduler.setInteraction(interaction, active: true)
        XCTAssertFalse(scheduler.maySubmit(permit))
        scheduler.release(permit)
        scheduler.setInteraction(interaction, active: false)
        let next = try await scheduler.acquire(.maintenance)
        scheduler.setEnvironmentAllowed(false)
        XCTAssertFalse(scheduler.maySubmit(next))
        scheduler.release(next)
    }

    @MainActor
    func testM07DrawableWaitDoesNotHoldGlobalGPUAdmission() async throws {
        let drawable = RenderEnergyScheduler()
        let gpu = RenderEnergyScheduler()
        let surface = try await drawable.acquire(.maintenance)
        defer { drawable.release(surface) }
        let prepare = try await gpu.acquire(.maintenance)
        XCTAssertTrue(gpu.owns(prepare))
        gpu.release(prepare)
        // Simuler nextDrawable en attente : le compute reste admissible.
        XCTAssertTrue(drawable.owns(surface))
        let compute = try await gpu.acquire(.maintenance)
        XCTAssertTrue(gpu.maySubmit(compute))
        XCTAssertTrue(drawable.owns(surface))
        gpu.release(compute)
        // Le présentateur doit réacquérir et revalider avant soumission.
        let present = try await gpu.acquire(.maintenance)
        let pencil = UUID()
        gpu.setInteraction(pencil, active: true)
        XCTAssertFalse(gpu.maySubmit(present))
        gpu.release(present)
        gpu.setInteraction(pencil, active: false)
        drawable.setEnvironmentAllowed(false)
        XCTAssertFalse(drawable.maySubmit(surface))
    }

    @MainActor
    func testM07RegionalInkSeamMatchesFullRaster() throws {
        // Une plume traverse la jointure x=256pt à 2x, horizontalement
        // et en diagonale. Comparer les pixels de chaque côté à PencilKit.
        let horizontal = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 220, y: 80), 0, 4), (CGPoint(x: 292, y: 80), 0.1, 4)], created: Date())
        let diagonal = GPenTEngine.makeStroke(type: .pen, color: .red,
            samples: [(CGPoint(x: 225, y: 110), 0, 6), (CGPoint(x: 287, y: 150), 0.1, 6)], created: Date())
        let drawing = PKDrawing(strokes: [horizontal, diagonal])
        let cache = RegionalInkRasterCache()
        let tiles = try XCTUnwrap(cache.update(drawing, scale: 2))
        XCTAssertEqual(tiles.count, 2)
        let left = try XCTUnwrap(tiles.first { $0.key == RenderTile(x: 0, y: 0) }?.raster.image.cgImage)
        let right = try XCTUnwrap(tiles.first { $0.key == RenderTile(x: 1, y: 0) }?.raster.image.cgImage)
        var full = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            full = drawing.image(from: CGRect(x: 0, y: 0, width: 512, height: 256), scale: 2)
        }
        let reference = try XCTUnwrap(full.cgImage)
        func rgba(_ image: CGImage, x: Int) throws -> [UInt8] {
            let crop = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: 0, width: 8, height: 512)))
            var result = [UInt8](repeating: 0, count: 8 * 512 * 4)
            try result.withUnsafeMutableBytes { raw in
                let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: 8, height: 512,
                    bitsPerComponent: 8, bytesPerRow: 8 * 4, space: color,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                context.interpolationQuality = .none
                context.setBlendMode(.copy)
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 8, height: 512))
            }
            return result
        }
        let expectedLeft = try rgba(reference, x: 504)
        let expectedRight = try rgba(reference, x: 512)
        let actualLeft = try rgba(left, x: 504)
        let actualRight = try rgba(right, x: 0)
        XCTAssertTrue(stride(from: 3, to: expectedLeft.count, by: 4).contains { expectedLeft[$0] > 128 })
        XCTAssertTrue(stride(from: 3, to: expectedRight.count, by: 4).contains { expectedRight[$0] > 128 })
        for (expected, actual) in [(expectedLeft, actualLeft), (expectedRight, actualRight)] {
            // Tolérance 8/255 par canal : les différences d'AA au bord
            // sont mesurables, un trait absent ou une couture opaque échoue.
            let worst = zip(expected, actual).map { abs(Int($0.0) - Int($0.1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(worst, 8, "Écart pixel à la jointure du raster régional")
        }
    }

    @MainActor
    func testM08SharedStrokePreparationAndActualRasterBudget() throws {
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 220, y: 80), 0, 4), (CGPoint(x: 292, y: 80), 0.1, 4)], created: Date())
        let budget = MarkerSurfaceBudget(limit: 16 * 1024 * 1024)
        let before = budget.bytes
        let cache = RegionalInkRasterCache(memoryBudget: budget)
        var tiles: [InkRasterTile]? = try XCTUnwrap(cache.update(PKDrawing(strokes: [stroke]), scale: 2))
        XCTAssertEqual(tiles?.count, 2)
        XCTAssertEqual(cache.preparedStrokes, 1)
        let bytes = try XCTUnwrap(tiles).compactMap { $0.raster.image.cgImage }.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        XCTAssertEqual(budget.bytes - before, bytes)
        cache.reset()
        XCTAssertEqual(budget.bytes - before, bytes)
        tiles = nil
        XCTAssertEqual(budget.bytes, before)
    }

    @MainActor
    func testM08MaskedPreparationRetainsExactFragmentBounds() throws {
        let pen = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 220, y: 80), 0, 4), (CGPoint(x: 292, y: 80), 0.1, 4)], created: Date())
        let drawing = PKDrawing(strokes: [pen])
        XCTAssertFalse(MaskedInkRaster.hasMask(pen))
        let erased = InkEraser.erase(drawing, coverage: InkEraser.coverage([CGPoint(x: 256, y: 80)], width: 10), partial: true)
        XCTAssertTrue(erased.changed)
        let stroke = try XCTUnwrap(erased.drawing.strokes.first)
        XCTAssertTrue(MaskedInkRaster.hasMask(stroke))
        let prepared = MaskedInkRaster.prepare(stroke)
        let native = try XCTUnwrap(prepared.unmasked)
        let mask = try XCTUnwrap(prepared.pageMask)
        XCTAssertEqual(prepared.bounds, native.renderBounds.intersection(mask.boundingBoxOfPath))
        XCTAssertEqual(prepared.rasterBounds, native.renderBounds.insetBy(dx: -4, dy: -4)
            .intersection(mask.boundingBoxOfPath.insetBy(dx: -1, dy: -1)))
        let cache = RegionalInkRasterCache(memoryBudget: MarkerSurfaceBudget(limit: 16 * 1024 * 1024))
        let tiles = try XCTUnwrap(cache.update(erased.drawing, scale: 2))
        XCTAssertEqual(tiles.count, 2)
        XCTAssertEqual(cache.preparedStrokes, 1)
    }

    func testM08HeadroomAndLayerBudget() {
        let compact = RenderEnergyProfile.make(memoryBytes: 8 * 1024 * 1024 * 1024,
            lowPower: false, thermal: .nominal, active: true, pressure: false, availableBytes: 192 * 1024 * 1024)
        XCTAssertEqual(compact.maxDrawableLayers, 12)
        let critical = RenderEnergyProfile.make(memoryBytes: 8 * 1024 * 1024 * 1024,
            lowPower: false, thermal: .nominal, active: true, pressure: false, availableBytes: 64 * 1024 * 1024)
        XCTAssertEqual(critical.surfaceBytes, 0)
        XCTAssertEqual(critical.inkRasterBytes, 0)
        let count = MarkerSurfaceBudget(limit: 2)
        let first = count.acquire(1)
        let second = count.acquire(1)
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNil(count.acquire(1))
        withExtendedLifetime((first, second)) {}
    }

    @MainActor
    func testM06RegionalInkAppendAndErasePreserveUnchangedTiles() throws {
        func stroke(_ x: CGFloat) -> PKStroke {
            GPenTEngine.makeStroke(type: .pen, color: .black,
                samples: [(CGPoint(x: x, y: 80), 0, 4), (CGPoint(x: x + 20, y: 80), 0.1, 4)], created: Date())
        }
        let left = stroke(30), right = stroke(320), more = stroke(70)
        let cache = RegionalInkRasterCache()
        let first = try XCTUnwrap(cache.update(PKDrawing(strokes: [left, right]), scale: 2))
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(cache.rasterizedTiles, 2)
        let next = try XCTUnwrap(cache.update(PKDrawing(strokes: [left, right, more]), scale: 2))
        XCTAssertEqual(cache.rasterizedTiles, 3)
        XCTAssertTrue(first[1].raster.image === next[1].raster.image)
        XCTAssertFalse(first[0].raster.image === next[0].raster.image)
        let erased = try XCTUnwrap(cache.update(PKDrawing(strokes: [right]), scale: 2))
        XCTAssertEqual(erased.count, 1)
        XCTAssertTrue(next[1].raster.image === erased[0].raster.image)
        XCTAssertEqual(cache.rasterizedTiles, 3)
        XCTAssertEqual(cache.update(PKDrawing(), scale: 2)?.count, 0)
    }

    func testM05PresentationRequiresMatchingGPUAndDrawableReceipts() {
        var gate = RenderPresentationGate()
        let old = gate.token
        gate.completedGPU(old)
        XCTAssertFalse(gate.isReady)
        gate.invalidate()
        gate.completedDrawable(old)
        XCTAssertFalse(gate.isReady)
        let current = gate.token
        gate.completedDrawable(current)
        XCTAssertFalse(gate.isReady)
        gate.completedGPU(current)
        XCTAssertTrue(gate.isReady)
        gate.invalidate()
        XCTAssertFalse(gate.isReady)
    }

    @MainActor
    func testM05ExperimentalInkCompositionSurvivesLastErasure() {
        let experimental = PageMarkerSource(experimentalMetal: true)
        let normal = PageMarkerSource()
        let empty = PKDrawing()
        experimental.setDrawing(empty)
        normal.setDrawing(empty)
        XCTAssertFalse(experimental.needsComposite)
        XCTAssertFalse(normal.needsComposite)
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 20, y: 20), 0, 4), (CGPoint(x: 90, y: 20), 0.1, 4)], created: Date())
        experimental.setDrawing(PKDrawing(strokes: [stroke]))
        XCTAssertFalse(experimental.needsComposite)
        XCTAssertNil(experimental.writingTiles)
        XCTAssertNil(experimental.writingRaster)
        experimental.setErasure(CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 100), transform: nil))
        XCTAssertTrue(experimental.needsComposite)
        XCTAssertNotNil(experimental.writingTiles)
        experimental.commitErasure(empty)
        XCTAssertTrue(experimental.needsComposite, "Ne pas révéler une ancienne toile pendant la gomme")
        XCTAssertTrue(experimental.holdsObjectErasePresentation)
        // PageCell ne libère cette présentation qu'après le handoff natif.
        experimental.releaseObjectErasePresentation()
        XCTAssertFalse(experimental.needsComposite, "La page vide reprend le chemin natif après handoff")
        XCTAssertNil(experimental.writingRaster)
        XCTAssertNil(experimental.writingTiles)
        XCTAssertNil(experimental.erasure)
        XCTAssertTrue(experimental.matchesCommittedDrawing(empty))
    }

    @MainActor
    func testRG136ScrollPreservesRegionalInkImages() throws {
        let source = PageMarkerSource(experimentalMetal: true)
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 20, y: 80), 0, 4), (CGPoint(x: 350, y: 80), 0.1, 4)], created: Date())
        let drawing = PKDrawing(strokes: [stroke])
        // La composition régionale reste nécessaire pendant le handoff de gomme ;
        // le scroll ne doit pas la reconstruire.
        source.setDrawing(drawing, holdingObjectErase: true)
        let initial = try XCTUnwrap(source.writingTiles)
        XCTAssertGreaterThanOrEqual(initial.count, 2)
        XCTAssertEqual(source.committedCount, 0)
        for x in stride(from: 0, through: 500, by: 25) {
            source.setMarkerVisible(true, viewport: CGRect(x: CGFloat(x), y: 0, width: 120, height: 200))
            let current = try XCTUnwrap(source.writingTiles)
            XCTAssertEqual(current.map(\.key), initial.map(\.key))
            XCTAssertEqual(current.count, initial.count)
            for (a, b) in zip(initial, current) {
                XCTAssertTrue(a.raster.image === b.raster.image)
            }
        }
        source.setMarkerVisible(false)
        source.setMarkerVisible(true, viewport: CGRect(x: 0, y: 0, width: 120, height: 200))
        let returned = try XCTUnwrap(source.writingTiles)
        XCTAssertEqual(returned.map(\.key), initial.map(\.key))
        for (a, b) in zip(initial, returned) {
            XCTAssertTrue(a.raster.image === b.raster.image)
        }
        XCTAssertTrue(source.matchesCommittedDrawing(drawing))
        source.endExperimentalInteraction()
    }

    @MainActor
    func testM05ResourceIdentityAndMaskCoverage() throws {
        #if targetEnvironment(simulator)
        let budget = MarkerSurfaceBudget(limit: 100)
        let lease = try XCTUnwrap(budget.acquire(64))
        XCTAssertEqual(lease.bytes, 64)
        XCTAssertNil(budget.acquire(64))
        print("M05: texture d'encre et masque GPU à vérifier sur appareil")
        #else
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let compositor = MetalAnnotationCompositor.shared else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).image {
            $0.cgContext.setFillColor(UIColor.red.withAlphaComponent(0.5).cgColor)
            $0.cgContext.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let manager = MetalAnnotationResources.shared
        let first = try XCTUnwrap(manager.ink(image, device: compositor.device))
        let reused = try XCTUnwrap(manager.ink(image, device: compositor.device))
        XCTAssertTrue(first === reused)
        let path = CGPath(rect: CGRect(x: 8, y: 8, width: 8, height: 8), transform: nil)
        let (mask, rect) = try XCTUnwrap(manager.mask(path, page: CGRect(x: 0, y: 0, width: 32, height: 32),
                                                     scale: 1, device: compositor.device))
        XCTAssertEqual(rect, CGRect(x: 6, y: 6, width: 12, height: 12))
        XCTAssertEqual(mask.texture.pixelFormat, .r8Unorm)
        var pixel = [UInt8](repeating: 0, count: 1)
        pixel.withUnsafeMutableBytes {
            mask.texture.getBytes($0.baseAddress!, bytesPerRow: 1, from: MTLRegionMake2D(5, 5, 1, 1), mipmapLevel: 0)
        }
        XCTAssertEqual(pixel[0], 255)
        pixel.withUnsafeMutableBytes {
            mask.texture.getBytes($0.baseAddress!, bytesPerRow: 1, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        }
        XCTAssertEqual(pixel[0], 0)
        #endif
    }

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

    @MainActor
    func testM04SharedSurfaceKeepsBudgetUntilImageReleased() async throws {
        #if targetEnvironment(simulator)
        let budget = MarkerSurfaceBudget(limit: 100)
        var lease: MarkerSurfaceBudget.Lease? = try XCTUnwrap(budget.acquire(60))
        XCTAssertEqual(budget.bytes, 60)
        XCTAssertNil(budget.acquire(41))
        XCTAssertEqual(lease?.bytes, 60)
        lease = nil
        XCTAssertEqual(budget.bytes, 0)
        print("M04: durée de vie CGImage/Metal à vérifier sur appareil ; budget testé")
        #else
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
        #endif
    }

    @MainActor
    func testM04VisiblePageIncrementalPublication() async throws {
        #if targetEnvironment(simulator)
        // Le même plan est exécuté sur simulateur, sans simuler un GPU.
        let grid = try XCTUnwrap(RenderTileGrid(width: 512, height: 256))
        var index = MarkerTileIndex()
        XCTAssertEqual(index.append([CGRect(x: 10, y: 10, width: 20, height: 20),
                                     CGRect(x: 300, y: 10, width: 20, height: 20)], grid: grid, scale: 1),
                       [.init(x: 0, y: 0), .init(x: 1, y: 0)])
        XCTAssertEqual(index.append([CGRect(x: 15, y: 15, width: 20, height: 20)], grid: grid, scale: 1),
                       [.init(x: 0, y: 0)])
        XCTAssertEqual(index.byTile[.init(x: 1, y: 0)], [1])
        print("M04: publication des textures partagées à vérifier sur appareil")
        #else
        guard #available(iOS 26.0, macCatalyst 26.0, *),
              let backend = Metal4FactorBackend.shared, backend.device.hasUnifiedMemory else { return }
        let cache = MarkerMetalPageCache()
        let page = UUID()
        func scene(_ revision: UInt64) -> MarkerMetalScene {
            .init(page: page, size: CGSize(width: 512, height: 256), scale: 1, dark: false, revision: revision)
        }
        let color = UIColor.yellow.withAlphaComponent(0.5).cgColor
        let first = PageMarkerSource.Paint.vector(CGPath(rect: CGRect(x: 10, y: 10, width: 30, height: 30), transform: nil), color)
        let right = PageMarkerSource.Paint.vector(CGPath(rect: CGRect(x: 300, y: 10, width: 30, height: 30), transform: nil), color)
        let delta = PageMarkerSource.Paint.vector(CGPath(rect: CGRect(x: 20, y: 20, width: 30, height: 30), transform: nil), color)
        cache.schedule(scene: scene(1), paints: [first, right], appendedFrom: nil, eligible: true, allowsWork: true)
        await cache.awaitIdle()
        let initial = try XCTUnwrap(cache.currentImages(for: scene(1)))
        XCTAssertEqual(initial.count, 2)
        let initialSubmissions = cache.gpuSubmissions
        XCTAssertEqual(initialSubmissions, backend.prepareVectorPipelines() ? 1 : 0,
                       "Facteurs vectoriels en un seul lot GPU ; sinon raster de référence")
        cache.schedule(scene: scene(2), paints: [first, right, delta], appendedFrom: (1, 2), eligible: true, allowsWork: false)
        XCTAssertNil(cache.currentImages(for: scene(2)))
        XCTAssertEqual(cache.gpuSubmissions, initialSubmissions)
        cache.schedule(scene: scene(2), paints: [first, right, delta], appendedFrom: (1, 2), eligible: true, allowsWork: true)
        await cache.awaitIdle()
        let appended = try XCTUnwrap(cache.currentImages(for: scene(2)))
        XCTAssertEqual(cache.gpuSubmissions, initialSubmissions + 1)
        XCTAssertTrue(initial[1].image === appended[1].image, "Tuile intacte réutilisée")
        XCTAssertFalse(initial[0].image === appended[0].image)
        XCTAssertNil(cache.currentImages(for: scene(1)))
        cache.schedule(scene: scene(3), paints: [right], appendedFrom: nil, eligible: true, allowsWork: true)
        await cache.awaitIdle()
        let erased = try XCTUnwrap(cache.currentImages(for: scene(3)))
        XCTAssertEqual(erased.count, 1)
        XCTAssertTrue(erased[0].image === appended[1].image, "Suppression : pas de recalcul de la tuile voisine")
        cache.schedule(scene: scene(3), paints: [right], appendedFrom: nil, eligible: false, allowsWork: true)
        XCTAssertNil(cache.currentImages(for: scene(3)))
        #endif
    }

    @MainActor
    func testM04MarkerRevisionAndGestureGates() {
        let source = PageMarkerSource()
        let marker = GPenTEngine.makeStroke(type: .monoline, color: UIColor.yellow.withAlphaComponent(0.5),
                                            samples: [(CGPoint(x: 20, y: 20), 0, 4), (CGPoint(x: 90, y: 20), 0.1, 4)],
                                            created: Date())
        XCTAssertFalse(source.markerVisible)
        XCTAssertTrue(source.markerWorkAllowed)
        source.setMarkerVisible(true)
        source.setActive(marker)
        XCTAssertFalse(source.markerWorkAllowed)
        XCTAssertEqual(source.markerRevision, 0)
        source.setDrawing(PKDrawing(strokes: [marker]))
        let revision = source.markerRevision
        XCTAssertGreaterThan(revision, 0)
        source.setActive(nil)
        XCTAssertTrue(source.markerWorkAllowed)
        XCTAssertEqual(source.markerRevision, revision)
        source.setDrawing(PKDrawing(strokes: [marker]))
        XCTAssertEqual(source.markerRevision, revision)
        source.setErasure(CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 100), transform: nil))
        XCTAssertFalse(source.markerWorkAllowed)
        source.commitErasure(PKDrawing())
        XCTAssertTrue(source.markerWorkAllowed)
        XCTAssertGreaterThan(source.markerRevision, revision)
        source.setMarkerVisible(false)
        XCTAssertFalse(source.markerVisible)
    }

    @MainActor
    func testM09RenderingEqualityRejectsChangedMaskAndGeometry() throws {
        let stroke = GPenTEngine.makeStroke(type: .pen, color: .black,
            samples: [(CGPoint(x: 20, y: 30), 0, 4), (CGPoint(x: 100, y: 30), 0.1, 4)], created: Date())
        let first = PKDrawing(strokes: [stroke])
        let second = PKDrawing(strokes: [stroke])
        XCTAssertTrue(EditorInkEquality.sameRendering(first.strokes, second.strokes))
        var moved = stroke
        moved.transform = CGAffineTransform(translationX: 1, y: 0)
        XCTAssertFalse(EditorInkEquality.sameRendering(first.strokes, [moved]))
        var recolored = stroke
        recolored.ink = PKInk(stroke.ink.inkType, color: .red)
        XCTAssertFalse(EditorInkEquality.sameRendering(first.strokes, [recolored]))
        var reseeded = stroke
        reseeded.randomSeed &+= 1
        XCTAssertFalse(EditorInkEquality.sameRendering(first.strokes, [reseeded]))
        let cut = InkEraser.erase(first, coverage: InkEraser.coverage([CGPoint(x: 60, y: 30)], width: 10), partial: true)
        XCTAssertTrue(cut.changed)
        XCTAssertFalse(EditorInkEquality.sameRendering(first.strokes, cut.drawing.strokes))
    }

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
