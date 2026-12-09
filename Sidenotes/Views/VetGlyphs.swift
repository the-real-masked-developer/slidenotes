import SwiftUI

/// Icônes de dossier : symboles Apple, plus des pictogrammes maison (médecine vétérinaire) dessinés en
/// monochrome, dans le même style plein. Nom « vet.xxx » pour les pictogrammes maison.
enum FolderSymbols {
    struct Group: Identifiable {
        let id: String
        let names: [String]
    }

    static let groups: [Group] = [
        Group(id: "Études", names: ["book.closed.fill", "books.vertical.fill", "graduationcap.fill", "text.book.closed.fill",
                                     "character.book.closed.fill", "pencil.and.ruler.fill", "lightbulb.fill", "star.fill",
                                     "calendar", "clock.fill", "flag.fill", "bolt.fill"]),
        Group(id: "Médecine vétérinaire", names: ["pawprint.fill", "dog.fill", "cat.fill", "vet.horse", "vet.cow", "vet.goat",
                                                   "hare.fill", "bird.fill", "fish.fill", "tortoise.fill", "lizard.fill", "ladybug.fill",
                                                   "vet.bacteria", "vet.virus", "heart.fill", "brain.head.profile", "lungs.fill",
                                                   "stethoscope", "testtube.2", "flask.fill", "syringe.fill", "pills.fill",
                                                   "cross.vial.fill", "bandage.fill", "medical.thermometer.fill", "waveform.path.ecg",
                                                   "drop.fill", "eye.fill", "ear.fill", "allergens", "vet.labcoat",
                                                   "list.clipboard.fill", "vet.ultrasound", "vet.xray", "cross.case.fill",
                                                   "staroflife.fill", "leaf.fill", "carrot.fill", "scalemass.fill"]),
        Group(id: "Sciences et autres", names: ["function", "sum", "x.squareroot", "percent", "atom", "globe.europe.africa.fill",
                                                 "map.fill", "building.columns.fill", "briefcase.fill", "chart.bar.fill",
                                                 "chart.line.uptrend.xyaxis", "eurosign.circle.fill", "cpu.fill", "desktopcomputer",
                                                 "chevron.left.forwardslash.chevron.right", "paintpalette.fill", "music.note",
                                                 "theatermasks.fill", "camera.fill", "quote.bubble.fill", "person.2.fill",
                                                 "gearshape.fill"]),
        // Collection Horizons 2026 : matières et passions (symboles Apple présents depuis iOS 16).
        Group(id: "Matières et passions", names: ["microbe.fill", "fossil.shell.fill", "mountain.2.fill", "sun.max.fill",
                                                   "moon.stars.fill", "flame.fill", "snowflake", "paperplane.fill",
                                                   "puzzlepiece.fill", "binoculars.fill", "sparkles", "wand.and.stars",
                                                   "hammer.fill", "wrench.and.screwdriver.fill", "ruler.fill", "cube.fill",
                                                   "chart.pie.fill", "doc.text.fill", "newspaper.fill", "archivebox.fill",
                                                   "checklist", "hourglass", "target", "trophy.fill",
                                                   "film.fill", "gamecontroller.fill", "headphones", "guitars.fill",
                                                   "airplane", "cup.and.saucer.fill", "fork.knife", "dumbbell.fill",
                                                   "figure.mind.and.body", "bubble.left.and.bubble.right.fill",
                                                   "character.bubble.fill", "laptopcomputer"]),
    ] + ScienceGlyphs.groups.map { Group(id: $0.name, names: $0.ids) }   // 50 pictogrammes « sci. » (Horizons 2026)

    static var all: [String] { groups.flatMap(\.names) }
}

/// Affiche une icône de dossier (symbole Apple ou pictogramme maison).
struct FolderGlyph: View {
    let name: String
    var body: some View {
        if name.hasPrefix("vet.") {
            VetGlyph(name: name).aspectRatio(1, contentMode: .fit)
        } else if name.hasPrefix("sci.") {
            ScienceGlyph(name: name).aspectRatio(1, contentMode: .fit)
        } else {
            Image(systemName: name).resizable().scaledToFit()
        }
    }
}

/// Pictogrammes maison, pleins, dessinés à partir de formes simples (nets à toutes les tailles).
struct VetGlyph: View {
    let name: String

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let ox = (size.width - s) / 2, oy = (size.height - s) / 2
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s)
            }
            func stroke(_ p: Path, _ w: CGFloat) -> Path {
                p.strokedPath(StrokeStyle(lineWidth: w * s, lineCap: .round, lineJoin: .round))
            }
            func fill(_ p: Path) { ctx.fill(p, with: .foreground, style: FillStyle(eoFill: true)) }

            switch name {
            case "vet.virus":
                var p = Path()
                p.addEllipse(in: rect(0.27, 0.27, 0.46, 0.46))
                for k in 0..<8 {
                    let a = Double(k) * .pi / 4
                    let c = CGFloat(cos(a)), d = CGFloat(sin(a))
                    var spike = Path()
                    spike.move(to: pt(0.5 + c * 0.2, 0.5 + d * 0.2))
                    spike.addLine(to: pt(0.5 + c * 0.37, 0.5 + d * 0.37))
                    p.addPath(stroke(spike, 0.05))
                    p.addEllipse(in: rect(0.5 + c * 0.41 - 0.055, 0.5 + d * 0.41 - 0.055, 0.11, 0.11))
                }
                fill(p)
                var holes = Path()                          // petites taches (évidées)
                for (x, y) in [(0.42, 0.42), (0.58, 0.46), (0.47, 0.6)] as [(CGFloat, CGFloat)] {
                    holes.addEllipse(in: rect(x - 0.04, y - 0.04, 0.08, 0.08))
                }
                ctx.blendMode = .destinationOut
                ctx.fill(holes, with: .color(.black))
                ctx.blendMode = .normal

            case "vet.bacteria":
                var rod = Path(roundedRect: rect(0.18, 0.38, 0.5, 0.24), cornerRadius: 0.12 * s)
                rod = rod.applying(CGAffineTransform(translationX: -pt(0.43, 0.5).x, y: -pt(0.43, 0.5).y)
                    .concatenating(CGAffineTransform(rotationAngle: -0.45))
                    .concatenating(CGAffineTransform(translationX: pt(0.43, 0.5).x, y: pt(0.43, 0.5).y)))
                var p = rod
                for k in 0..<3 {
                    var f = Path()
                    let y0 = 0.36 + CGFloat(k) * 0.08
                    f.move(to: pt(0.62, y0))
                    f.addCurve(to: pt(0.92, y0 + 0.06), control1: pt(0.72, y0 - 0.08), control2: pt(0.8, y0 + 0.16))
                    p.addPath(stroke(f, 0.035))
                }
                fill(p)

            case "vet.cow":
                var p = Path()
                p.addEllipse(in: rect(0.3, 0.24, 0.4, 0.5))                  // tête
                p.addEllipse(in: rect(0.27, 0.58, 0.46, 0.32))                // museau
                p.addEllipse(in: rect(0.06, 0.3, 0.27, 0.13))                 // oreilles
                p.addEllipse(in: rect(0.67, 0.3, 0.27, 0.13))
                var horns = Path()
                horns.move(to: pt(0.37, 0.3)); horns.addQuadCurve(to: pt(0.2, 0.1), control: pt(0.22, 0.28))
                horns.move(to: pt(0.63, 0.3)); horns.addQuadCurve(to: pt(0.8, 0.1), control: pt(0.78, 0.28))
                p.addPath(stroke(horns, 0.07))
                fill(p)
                var holes = Path()
                holes.addEllipse(in: rect(0.38, 0.42, 0.06, 0.06)); holes.addEllipse(in: rect(0.56, 0.42, 0.06, 0.06))
                holes.addEllipse(in: rect(0.38, 0.72, 0.07, 0.06)); holes.addEllipse(in: rect(0.55, 0.72, 0.07, 0.06))
                ctx.blendMode = .destinationOut
                ctx.fill(holes, with: .color(.black))
                ctx.blendMode = .normal

            case "vet.goat":
                var p = Path()
                var face = Path()
                face.move(to: pt(0.34, 0.3))
                face.addQuadCurve(to: pt(0.66, 0.3), control: pt(0.5, 0.2))
                face.addLine(to: pt(0.6, 0.72))
                face.addQuadCurve(to: pt(0.4, 0.72), control: pt(0.5, 0.84))
                face.closeSubpath()
                p.addPath(face)
                var beard = Path()
                beard.move(to: pt(0.44, 0.76)); beard.addLine(to: pt(0.56, 0.76)); beard.addLine(to: pt(0.5, 0.96))
                beard.closeSubpath()
                p.addPath(beard)
                var ears = Path()
                ears.addEllipse(in: rect(0.08, 0.34, 0.28, 0.11))
                ears.addEllipse(in: rect(0.64, 0.34, 0.28, 0.11))
                p.addPath(ears)
                var horns = Path()
                horns.move(to: pt(0.42, 0.27)); horns.addQuadCurve(to: pt(0.26, 0.04), control: pt(0.3, 0.22))
                horns.move(to: pt(0.58, 0.27)); horns.addQuadCurve(to: pt(0.74, 0.04), control: pt(0.7, 0.22))
                p.addPath(stroke(horns, 0.07))
                fill(p)
                var holes = Path()
                holes.addEllipse(in: rect(0.4, 0.42, 0.06, 0.05)); holes.addEllipse(in: rect(0.54, 0.42, 0.06, 0.05))
                ctx.blendMode = .destinationOut
                ctx.fill(holes, with: .color(.black))
                ctx.blendMode = .normal

            case "vet.horse":
                var p = Path()
                p.move(to: pt(0.3, 0.96))
                p.addLine(to: pt(0.3, 0.6))
                p.addQuadCurve(to: pt(0.4, 0.2), control: pt(0.28, 0.32))
                p.addLine(to: pt(0.42, 0.05))                                // oreille
                p.addLine(to: pt(0.5, 0.17))
                p.addQuadCurve(to: pt(0.82, 0.5), control: pt(0.68, 0.22))
                p.addQuadCurve(to: pt(0.8, 0.7), control: pt(0.92, 0.64))     // museau
                p.addQuadCurve(to: pt(0.6, 0.62), control: pt(0.7, 0.72))
                p.addQuadCurve(to: pt(0.62, 0.96), control: pt(0.54, 0.78))
                p.closeSubpath()
                var mane = Path()
                mane.move(to: pt(0.36, 0.24)); mane.addQuadCurve(to: pt(0.22, 0.74), control: pt(0.2, 0.42))
                p.addPath(stroke(mane, 0.07))
                fill(p)
                var eye = Path()
                eye.addEllipse(in: rect(0.53, 0.32, 0.06, 0.06))
                ctx.blendMode = .destinationOut
                ctx.fill(eye, with: .color(.black))
                ctx.blendMode = .normal

            case "vet.labcoat":
                var p = Path()
                p.move(to: pt(0.36, 0.12))
                p.addLine(to: pt(0.64, 0.12))
                p.addLine(to: pt(0.86, 0.28))
                p.addLine(to: pt(0.9, 0.74))
                p.addLine(to: pt(0.78, 0.76))
                p.addLine(to: pt(0.74, 0.44))
                p.addLine(to: pt(0.72, 0.92))
                p.addLine(to: pt(0.28, 0.92))
                p.addLine(to: pt(0.26, 0.44))
                p.addLine(to: pt(0.22, 0.76))
                p.addLine(to: pt(0.1, 0.74))
                p.addLine(to: pt(0.14, 0.28))
                p.closeSubpath()
                fill(p)
                var holes = Path()
                holes.move(to: pt(0.42, 0.12)); holes.addLine(to: pt(0.58, 0.12)); holes.addLine(to: pt(0.5, 0.42))
                holes.closeSubpath()                                          // col en V
                holes.addRect(rect(0.49, 0.42, 0.02, 0.5))                    // fermeture
                holes.addRect(rect(0.33, 0.62, 0.11, 0.025))                  // poches
                holes.addRect(rect(0.56, 0.62, 0.11, 0.025))
                ctx.blendMode = .destinationOut
                ctx.fill(holes, with: .color(.black))
                ctx.blendMode = .normal

            case "vet.xray":
                var frame = Path(roundedRect: rect(0.12, 0.08, 0.76, 0.84), cornerRadius: 0.08 * s)
                frame.addRoundedRect(in: rect(0.18, 0.14, 0.64, 0.72), cornerSize: CGSize(width: 0.04 * s, height: 0.04 * s))
                fill(frame)
                var bones = Path()
                var spine = Path()
                spine.move(to: pt(0.5, 0.2)); spine.addLine(to: pt(0.5, 0.8))
                bones.addPath(stroke(spine, 0.05))
                for k in 0..<4 {
                    let y = 0.3 + CGFloat(k) * 0.12
                    var rib = Path()
                    rib.move(to: pt(0.5, y)); rib.addQuadCurve(to: pt(0.27, y + 0.1), control: pt(0.3, y - 0.03))
                    rib.move(to: pt(0.5, y)); rib.addQuadCurve(to: pt(0.73, y + 0.1), control: pt(0.7, y - 0.03))
                    bones.addPath(stroke(rib, 0.035))
                }
                ctx.fill(bones, with: .foreground)

            case "vet.ultrasound":
                var p = Path(roundedRect: rect(0.41, 0.28, 0.18, 0.38), cornerRadius: 0.06 * s)   // poignée
                var head = Path()
                head.move(to: pt(0.36, 0.62)); head.addLine(to: pt(0.64, 0.62)); head.addLine(to: pt(0.68, 0.74))
                head.addQuadCurve(to: pt(0.32, 0.74), control: pt(0.5, 0.8))
                head.closeSubpath()
                p.addPath(head)
                var cable = Path()
                cable.move(to: pt(0.5, 0.3)); cable.addQuadCurve(to: pt(0.74, 0.06), control: pt(0.52, 0.06))
                p.addPath(stroke(cable, 0.04))
                for (k, r) in ([0.1, 0.16] as [CGFloat]).enumerated() {
                    var wave = Path()
                    wave.addArc(center: pt(0.5, 0.74), radius: (r + 0.02 * CGFloat(k)) * s,
                                startAngle: .degrees(55), endAngle: .degrees(125), clockwise: false)
                    p.addPath(stroke(wave, 0.035))
                }
                fill(p)

            default:
                break
            }
        }
    }
}
