import SwiftUI

/// Icône du surligneur : feutre à pointe biseautée penché, contour noir, bague grise, et le trait surligné dessous.
/// Le corps, la pointe et le trait prennent la couleur du surligneur choisi.
struct HighlighterIcon: View {
    var color: Color
    var outline = Color(white: 0.08)
    var collar = Color(hex: "#6E6A72")

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let line = side * HighlighterPart.outlineRatio
            let style = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
            ZStack {
                // Contour : chaque partie est d'abord tracée en noir épais, puis remplie par-dessus ;
                // les petits espaces entre les parties deviennent les traits noirs qui les séparent.
                HighlighterPart(kind: .body).stroke(outline, style: style)
                HighlighterPart(kind: .collar).stroke(outline, style: style)
                HighlighterPart(kind: .tip).stroke(outline, style: style)
                HighlighterPart(kind: .body).fill(color)
                HighlighterPart(kind: .collar).fill(collar)
                HighlighterPart(kind: .tip).fill(color)
                HighlighterPart(kind: .mark).fill(color)
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Parties de l'icône, dessinées d'après le modèle (coordonnées sur 1254 × 1254, recadrées sur le dessin).
struct HighlighterPart: Shape {
    enum Kind { case body, collar, tip, mark }
    let kind: Kind

    /// Zone utile du modèle (le reste est du vide) et épaisseur du contour, en part du côté de l'icône.
    private static let crop: (origin: CGFloat, size: CGFloat) = (0.145, 0.75)
    static let outlineRatio: CGFloat = 0.066 / 0.75

    func path(in r: CGRect) -> Path {
        let side = min(r.width, r.height)
        let ox = r.midX - side / 2, oy = r.midY - side / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let u = (x / 1254 - Self.crop.origin) / Self.crop.size
            let v = (y / 1254 - Self.crop.origin) / Self.crop.size
            return CGPoint(x: ox + u * side, y: oy + v * side)
        }
        var path = Path()
        switch kind {
        case .body:                                  // corps (couleur du surligneur)
            path.move(to: p(498, 447))
            path.addLine(to: p(697, 236))
            path.addLine(to: p(1022, 688))
            path.addLine(to: p(848, 835))
            path.closeSubpath()
        case .collar:                                // bague grise, côté gauche un peu creusé
            path.move(to: p(478, 515))
            path.addQuadCurve(to: p(437, 712), control: p(446, 600))
            path.addLine(to: p(375, 797))
            path.addLine(to: p(527, 962))
            path.addQuadCurve(to: p(660, 870), control: p(612, 885))
            path.addLine(to: p(780, 866))
            path.closeSubpath()
        case .tip:                                   // pointe biseautée (couleur du surligneur)
            path.move(to: p(360, 877))
            path.addLine(to: p(456, 983))
            path.addLine(to: p(407, 1032))
            path.addLine(to: p(258, 1033))
            path.addQuadCurve(to: p(268, 982), control: p(236, 1012))
            path.closeSubpath()
        case .mark:                                  // le trait surligné, sous le feutre
            let a = p(572, 1012), b = p(1020, 1076)
            path.addRoundedRect(in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y),
                                cornerSize: CGSize(width: (b.y - a.y) / 2, height: (b.y - a.y) / 2))
        }
        return path
    }
}
