// Reproductible, sans dépendance externe : swift scripts/render_app_icons.swift
// Le tracé vectoriel reproduit exactement Knowledge Flow 03, sans translation.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct Block: Decodable {
    let color: String
    let x: Double
    let y: Double
}

struct Palette: Decodable {
    let id: String
    let schema: String
    let shape: String
    let glass: Bool
    let background: String
    let top: Block
    let bottom: Block
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("docs/design/approved/knowledge-flow-palettes.json")
let catalog = root.appendingPathComponent("Sidenotes/GeneratedIcons.xcassets", isDirectory: true)
let palettes = try JSONDecoder().decode([Palette].self, from: Data(contentsOf: source))

func rgb(_ hex: String) -> [CGFloat] {
    precondition(hex.count == 7 && hex.first == "#" && UInt32(hex.dropFirst(), radix: 16) != nil)
    let n = UInt32(hex.dropFirst(), radix: 16)!
    return [CGFloat((n >> 16) & 255) / 255, CGFloat((n >> 8) & 255) / 255, CGFloat(n & 255) / 255]
}

func color(_ rgb: [CGFloat], alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: rgb + [alpha])!
}

func mix(_ values: [CGFloat], toward target: CGFloat, amount: CGFloat) -> [CGFloat] {
    values.map { $0 * (1 - amount) + target * amount }
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func blockPath(top: Bool) -> CGPath {
    let p = CGMutablePath()
    if top {
        p.move(to: point(19, 30))
        p.addQuadCurve(to: point(28, 21), control: point(19, 21))
        p.addLine(to: point(65, 21))
        p.addQuadCurve(to: point(77, 32), control: point(77, 21))
        p.addLine(to: point(77, 40))
        p.addLine(to: point(39, 40))
        p.addQuadCurve(to: point(29, 50), control: point(29, 40))
        p.addLine(to: point(29, 57))
        p.addLine(to: point(19, 57))
    } else {
        p.move(to: point(81, 70))
        p.addQuadCurve(to: point(72, 79), control: point(81, 79))
        p.addLine(to: point(35, 79))
        p.addQuadCurve(to: point(23, 68), control: point(23, 79))
        p.addLine(to: point(23, 60))
        p.addLine(to: point(61, 60))
        p.addQuadCurve(to: point(71, 50), control: point(71, 60))
        p.addLine(to: point(71, 43))
        p.addLine(to: point(81, 43))
    }
    p.closeSubpath()
    return p
}

func drawBlock(_ context: CGContext, path: CGPath, base: [CGFloat]) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -1.4), blur: 1.1,
                      color: color([0, 0, 0], alpha: 0.20))
    context.addPath(path)
    context.setFillColor(color(base))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(path)
    context.clip()
    let b = path.boundingBoxOfPath
    // Couleurs de base conservées au milieu ; reflets et ombres discrets.
    let g = gradient([color(mix(base, toward: 1, amount: 0.26)), color(base),
                      color(mix(base, toward: 0, amount: 0.13))], [0, 0.4, 1])
    context.drawLinearGradient(g, start: point(b.minX, b.minY),
                               end: point(b.minX + 0.8 * b.width, b.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()

    context.addPath(path)
    context.setStrokeColor(color([1, 1, 1], alpha: 0.53))
    context.setLineWidth(0.35)
    context.strokePath()
}

func render(_ palette: Palette, size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: CGFloat(size) / 100, y: -CGFloat(size) / 100)
    ctx.setShouldAntialias(true)
    ctx.setFillColor(color(rgb(palette.background)))
    ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))

    let reflection = gradient([color([1, 1, 1], alpha: 0.22),
                               color([1, 1, 1], alpha: 0)], [0, 1])
    ctx.saveGState()
    ctx.translateBy(x: 18, y: 0)
    ctx.scaleBy(x: 1.5, y: 1)
    ctx.drawRadialGradient(reflection, startCenter: .zero, startRadius: 0,
                           endCenter: .zero, endRadius: 65, options: [])
    ctx.restoreGState()
    ctx.drawLinearGradient(gradient([color([1, 1, 1], alpha: 0.07),
                                     color([1, 1, 1], alpha: 0)], [0, 1]),
                           start: .zero, end: point(60, 60),
                           options: [.drawsAfterEndLocation])
    ctx.translateBy(x: 8.5, y: 8.5)
    ctx.scaleBy(x: 0.83, y: 0.83)
    drawBlock(ctx, path: blockPath(top: true), base: rgb(palette.top.color))
    drawBlock(ctx, path: blockPath(top: false), base: rgb(palette.bottom.color))
    return ctx.makeImage()!
}

func writeJSON(_ value: [String: Any], at url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url, options: .atomic)
}

func writePNG(_ image: CGImage, at url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}

let names = ["lavender": ("AppIconLavande", "IconPreviewLavande"),
             "plum": ("AppIcon", "IconPreviewPrune"),
             "porcelain": ("AppIconPorcelaine", "IconPreviewPorcelaine")]
precondition(palettes.count == names.count && Set(palettes.map(\.id)) == Set(names.keys))
let info: [String: Any] = ["author": "xcode", "version": 1]
try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
try writeJSON(["info": info], at: catalog.appendingPathComponent("Contents.json"))
for palette in palettes {
    precondition(palette.schema == "sidenotes-logo-v1" && palette.shape == "original" && palette.glass)
    precondition(palette.top.x == 0 && palette.top.y == 0 && palette.bottom.x == 0 && palette.bottom.y == 0)
    let (appName, previewName) = names[palette.id]!
    let appSet = catalog.appendingPathComponent(appName + ".appiconset", isDirectory: true)
    let previewSet = catalog.appendingPathComponent(previewName + ".imageset", isDirectory: true)
    try FileManager.default.createDirectory(at: appSet, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: previewSet, withIntermediateDirectories: true)
    try writePNG(render(palette, size: 1024), at: appSet.appendingPathComponent("Icon.png"))
    try writeJSON(["info": info, "images": [["filename": "Icon.png", "idiom": "universal",
                   "platform": "ios", "size": "1024x1024"]]], at: appSet.appendingPathComponent("Contents.json"))
    try writePNG(render(palette, size: 256), at: previewSet.appendingPathComponent("Preview.png"))
    try writeJSON(["info": info, "images": [["filename": "Preview.png", "idiom": "universal"]]],
                  at: previewSet.appendingPathComponent("Contents.json"))
    // Conserver l'identifiant alternatif Prune des installations précédentes.
    if palette.id == "plum" {
        let legacy = catalog.appendingPathComponent("AppIconPrune.appiconset", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.path) { try FileManager.default.removeItem(at: legacy) }
        try FileManager.default.copyItem(at: appSet, to: legacy)
    }
    print("Icône générée : \(appName)")
}
