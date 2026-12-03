import SwiftUI
import UIKit

/// Icônes des outils d'écriture, dessinées d'après les modèles fournis par l'utilisateur : contour noir,
/// parties à la couleur de l'outil (et sa version pâle), barre claire ou bague grise, trait dessous.
/// Toutes à la même taille ; vectorielles, donc nettes partout.
enum ToolIconKind: String, CaseIterable {
    case highlighter, ballpoint, fountain, brush

    /// Icône du type de stylo choisi.
    static func of(_ style: PenStyle) -> ToolIconKind {
        switch style {
        case .ballpoint: return .ballpoint
        case .fountain: return .fountain
        case .brush: return .brush
        }
    }
}

struct ToolIcon: View {
    let kind: ToolIconKind
    /// Couleur de l'outil (« #RRGGBB »).
    let hex: String

    var body: some View {
        let main = Color(hex: hex)
        let pale = ToolIconPalette.pale(hex)
        ZStack {
            ForEach(Array(ToolIconData.parts(kind).enumerated()), id: \.offset) { _, part in
                ToolIconShape(polygons: part.polygons)
                    .fill(ToolIconPalette.color(part.role, main: main, pale: pale), style: FillStyle(eoFill: true))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

enum ToolIconPalette {
    static let outline = Color(white: 0.08)
    static let light = Color(hex: "#ECEBF0")
    static let gray = Color(hex: "#6E6A72")

    static func color(_ role: ToolIconData.Role, main: Color, pale: Color) -> Color {
        switch role {
        case .outline: return outline
        case .main, .mark: return main
        case .pale: return pale
        case .light: return light
        case .gray: return gray
        }
    }

    /// Version pâle de la couleur (mélangée de blanc), pour la pointe du stylo bille et la virole du pinceau.
    static func pale(_ hex: String) -> Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(Color(hex: hex)).getRed(&r, green: &g, blue: &b, alpha: &a)
        let t: CGFloat = 0.62
        return Color(red: Double(r + (1 - r) * t), green: Double(g + (1 - g) * t), blue: Double(b + (1 - b) * t))
    }
}

/// Une partie de l'icône : contour + trous éventuels (remplissage pair-impair), lissés par des courbes.
struct ToolIconShape: Shape {
    let polygons: [[CGFloat]]

    func path(in r: CGRect) -> Path {
        let side = min(r.width, r.height)
        let ox = r.midX - side / 2, oy = r.midY - side / 2
        var path = Path()
        for flat in polygons {
            let n = flat.count / 2
            guard n >= 3 else { continue }
            func pt(_ i: Int) -> CGPoint {
                let k = ((i % n) + n) % n
                return CGPoint(x: ox + flat[2 * k] * side, y: oy + flat[2 * k + 1] * side)
            }
            func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            // Courbes entre les milieux des côtés (sommets = points de contrôle) : contours arrondis, comme le modèle.
            path.move(to: mid(pt(n - 1), pt(0)))
            for i in 0..<n {
                path.addQuadCurve(to: mid(pt(i), pt(i + 1)), control: pt(i))
            }
            path.closeSubpath()
        }
        return path
    }
}

/// Formes relevées sur les modèles (coordonnées de 0 à 1 dans un carré commun à chaque icône).
enum ToolIconData {
    enum Role { case outline, main, pale, light, gray, mark }
    struct Part {
        let role: Role
        let polygons: [[CGFloat]]
        init(_ role: Role, _ polygons: [[CGFloat]]) { self.role = role; self.polygons = polygons }
    }

    static func parts(_ kind: ToolIconKind) -> [Part] {
        switch kind {
        case .highlighter: return highlighter
        case .ballpoint: return ballpoint
        case .fountain: return fountain
        case .brush: return brush
        }
    }

    static let highlighter: [Part] = [
        Part(.outline, [[0.469, 0.052, 0.535, 0.063, 0.581, 0.110, 0.888, 0.498, 0.904, 0.537, 0.900, 0.579, 0.873, 0.617, 0.654, 0.771, 0.500, 0.775, 0.462, 0.794, 0.362, 0.883, 0.300, 0.879, 0.273, 0.906, 0.231, 0.921, 0.119, 0.937, 0.058, 0.933, 0.023, 0.898, 0.019, 0.844, 0.042, 0.798, 0.127, 0.713, 0.123, 0.660, 0.200, 0.560, 0.235, 0.306, 0.423, 0.075, 0.465, 0.056]]),
        Part(.main, [[0.477, 0.110, 0.504, 0.110, 0.531, 0.133, 0.850, 0.533, 0.850, 0.560, 0.842, 0.571, 0.669, 0.698, 0.654, 0.698, 0.604, 0.648, 0.300, 0.321, 0.300, 0.310, 0.315, 0.290, 0.473, 0.113]]),
        Part(.main, [[0.162, 0.744, 0.169, 0.744, 0.262, 0.837, 0.262, 0.852, 0.238, 0.871, 0.223, 0.875, 0.081, 0.890, 0.065, 0.871, 0.073, 0.837, 0.158, 0.748]]),
        Part(.gray, [[0.281, 0.410, 0.300, 0.421, 0.542, 0.679, 0.573, 0.713, 0.573, 0.721, 0.512, 0.721, 0.469, 0.733, 0.427, 0.760, 0.350, 0.829, 0.342, 0.829, 0.181, 0.671, 0.181, 0.663, 0.231, 0.606, 0.254, 0.567, 0.269, 0.506, 0.277, 0.413]]),
        Part(.mark, [[0.477, 0.879, 0.958, 0.879, 0.977, 0.894, 0.981, 0.921, 0.973, 0.937, 0.954, 0.948, 0.481, 0.948, 0.458, 0.929, 0.458, 0.898, 0.473, 0.883]])
    ]

    static let ballpoint: [Part] = [
        Part(.outline, [[0.577, 0.019, 0.607, 0.022, 0.642, 0.040, 0.932, 0.336, 0.950, 0.374, 0.950, 0.422, 0.938, 0.451, 0.834, 0.558, 0.796, 0.575, 0.749, 0.572, 0.379, 0.851, 0.130, 0.978, 0.098, 0.981, 0.074, 0.972, 0.050, 0.939, 0.050, 0.904, 0.107, 0.765, 0.160, 0.649, 0.417, 0.262, 0.402, 0.217, 0.414, 0.161, 0.527, 0.037, 0.574, 0.022]]),
        Part(.main, [[0.568, 0.078, 0.601, 0.081, 0.893, 0.380, 0.896, 0.413, 0.888, 0.428, 0.802, 0.513, 0.790, 0.519, 0.766, 0.516, 0.464, 0.217, 0.462, 0.191, 0.527, 0.117, 0.565, 0.081]]),
        Part(.pale, [[0.172, 0.753, 0.183, 0.753, 0.228, 0.797, 0.260, 0.833, 0.260, 0.848, 0.118, 0.922, 0.107, 0.922, 0.107, 0.910, 0.172, 0.756]]),
        Part(.light, [[0.450, 0.315, 0.473, 0.315, 0.476, 0.327, 0.491, 0.333, 0.568, 0.410, 0.568, 0.419, 0.660, 0.501, 0.660, 0.513, 0.686, 0.528, 0.686, 0.549, 0.675, 0.549, 0.672, 0.564, 0.648, 0.584, 0.459, 0.729, 0.444, 0.732, 0.423, 0.756, 0.340, 0.812, 0.328, 0.812, 0.228, 0.712, 0.216, 0.667, 0.435, 0.336, 0.450, 0.330, 0.450, 0.318]]),
        Part(.mark, [[0.396, 0.889, 0.908, 0.889, 0.929, 0.901, 0.938, 0.928, 0.929, 0.948, 0.905, 0.960, 0.396, 0.960, 0.382, 0.954, 0.367, 0.933, 0.367, 0.916, 0.373, 0.904, 0.393, 0.892]])
    ]

    static let fountain: [Part] = [
        Part(.outline, [[0.561, 0.019, 0.604, 0.027, 0.969, 0.392, 0.977, 0.447, 0.965, 0.471, 0.859, 0.541, 0.753, 0.557, 0.710, 0.624, 0.635, 0.788, 0.314, 0.871, 0.066, 0.981, 0.031, 0.973, 0.023, 0.930, 0.153, 0.580, 0.212, 0.353, 0.423, 0.259, 0.443, 0.239, 0.439, 0.168, 0.459, 0.121, 0.522, 0.039, 0.557, 0.023]]),
        Part(.main, [[0.569, 0.078, 0.584, 0.078, 0.922, 0.416, 0.922, 0.427, 0.914, 0.435, 0.832, 0.486, 0.761, 0.486, 0.737, 0.474, 0.514, 0.251, 0.498, 0.208, 0.502, 0.172, 0.565, 0.082]]),
        Part(.main, [[0.412, 0.522, 0.451, 0.526, 0.471, 0.553, 0.471, 0.577, 0.463, 0.592, 0.443, 0.608, 0.412, 0.608, 0.384, 0.580, 0.384, 0.549, 0.408, 0.526]]),
        Part(.light, [[0.455, 0.310, 0.478, 0.310, 0.690, 0.522, 0.690, 0.537, 0.635, 0.631, 0.592, 0.737, 0.435, 0.769, 0.208, 0.847, 0.208, 0.832, 0.369, 0.667, 0.416, 0.675, 0.467, 0.667, 0.526, 0.612, 0.533, 0.537, 0.510, 0.494, 0.455, 0.459, 0.388, 0.463, 0.341, 0.498, 0.321, 0.533, 0.325, 0.620, 0.164, 0.788, 0.149, 0.788, 0.263, 0.400, 0.451, 0.314]]),
        Part(.mark, [[0.906, 0.867, 0.953, 0.871, 0.969, 0.887, 0.977, 0.906, 0.965, 0.945, 0.945, 0.965, 0.914, 0.981, 0.345, 0.981, 0.325, 0.961, 0.333, 0.934, 0.345, 0.926, 0.639, 0.922, 0.777, 0.902, 0.902, 0.871]])
    ]

    static let brush: [Part] = [
        Part(.outline, [[0.575, 0.019, 0.606, 0.019, 0.647, 0.040, 0.957, 0.350, 0.967, 0.370, 0.960, 0.422, 0.906, 0.483, 0.861, 0.514, 0.790, 0.548, 0.715, 0.568, 0.694, 0.660, 0.660, 0.728, 0.575, 0.824, 0.524, 0.861, 0.384, 0.930, 0.261, 0.964, 0.169, 0.977, 0.047, 0.971, 0.033, 0.953, 0.036, 0.919, 0.118, 0.885, 0.159, 0.838, 0.179, 0.783, 0.190, 0.538, 0.227, 0.425, 0.261, 0.374, 0.316, 0.326, 0.360, 0.302, 0.425, 0.285, 0.445, 0.207, 0.490, 0.115, 0.538, 0.040, 0.572, 0.023]]),
        Part(.main, [[0.432, 0.350, 0.452, 0.350, 0.647, 0.548, 0.643, 0.589, 0.623, 0.653, 0.575, 0.728, 0.517, 0.783, 0.449, 0.827, 0.306, 0.885, 0.224, 0.906, 0.183, 0.909, 0.183, 0.902, 0.224, 0.851, 0.248, 0.786, 0.258, 0.694, 0.255, 0.561, 0.261, 0.510, 0.272, 0.480, 0.299, 0.432, 0.333, 0.394, 0.374, 0.367, 0.428, 0.353]]),
        Part(.pale, [[0.595, 0.081, 0.613, 0.081, 0.909, 0.377, 0.909, 0.394, 0.861, 0.439, 0.776, 0.486, 0.732, 0.500, 0.705, 0.500, 0.500, 0.292, 0.500, 0.261, 0.524, 0.193, 0.592, 0.084]]),
        Part(.mark, [[0.551, 0.902, 0.933, 0.902, 0.953, 0.913, 0.960, 0.923, 0.964, 0.953, 0.943, 0.977, 0.930, 0.981, 0.551, 0.981, 0.531, 0.971, 0.520, 0.953, 0.520, 0.930, 0.527, 0.916, 0.548, 0.906]])
    ]
}
