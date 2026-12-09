import SwiftUI
import Observation

/// Palette de couleurs : intégrée (modernes, harmonieuses) ou créée par l'utilisateur.
struct UserPalette: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var colors: [String]
    var builtIn = false
}

/// Couleurs de l'app, pensées pour 2026 : tons calmes et naturels, encres lisibles, accents profonds.
enum Swatches {
    static let essentials = ["#1E2430", "#5B6472", "#2E5BBA", "#1F7A6D", "#C2502E", "#B23A48", "#7A4FB3", "#8A6A55"]
    static let earth = ["#8A6A55", "#B8735A", "#D9A441", "#6F7D4E", "#3E6B5A", "#1F5A55", "#A3877A", "#E6D8C3"]
    static let pastels = ["#FFE07A", "#FFC3A0", "#F5B3C4", "#CDB8F0", "#A9DFBF", "#A8D8F0", "#E8E2D6", "#D8E8A8"]
    static let vivid = ["#FF5A5F", "#FF9F1C", "#FFD23F", "#2EC4B6", "#3A86FF", "#8338EC", "#FF006E", "#06D6A0"]
    static let night = ["#0F172A", "#1E293B", "#334155", "#475569", "#0B3C5D", "#2F2440", "#3B2F2F", "#14342B"]

    /// Encres 2026 : 16 encres harmonieuses, lisibles sur papier clair (luminosité et intensité équilibrées).
    /// Neutres profonds, bleus, sarcelle (« Transformative Teal », couleur 2026 WGSN × Coloro), verts naturels,
    /// tons chauds (ocre, safran, terracotta, corail), baies (framboise, prune) et la lavande de l'app.
    static let penDefaults = ["#1C1B22", "#4A4E5A", "#1F3A68", "#2F62C9", "#0F6E73", "#3C8C6E", "#6E8B3D", "#B8862B",
                              "#E3A21A", "#C9662B", "#D2503A", "#B83256", "#8E3A86", "#6A55B8", "#8A6A55", "#5E7C99"]
    /// Surligneurs fluo : couleurs vives et saturées, faites pour mémoriser (code couleur par type d'information).
    /// Posées sous l'écriture et en transparence, elles ne masquent jamais le texte.
    static let highlighterDefaults = ["#FFF200", "#B6FF00", "#2BFF88", "#00E5FF", "#3D8BFF", "#A35CFF", "#F040FF",
                                      "#FF4FA3", "#FF6A2B", "#FFB000"]
    static let highlighterNames = ["Jaune fluo", "Citron vert", "Vert fluo", "Cyan", "Bleu électrique", "Violet",
                                   "Magenta", "Rose fluo", "Orange fluo", "Ambre"]
    /// Surligneurs doux (pastels), l'ancienne série.
    static let softHighlighters = ["#FFE58A", "#FFD0A8", "#FFB8C8", "#E2C6F5", "#C7D2FF", "#B8E6F0", "#B9EBD8",
                                   "#D9EDB0", "#F3E3C3", "#FFC9E9"]
    /// Anciennes valeurs par défaut (remplacées automatiquement si l'utilisateur ne les a pas modifiées).
    static let oldPenDefaults = ["#1E2430", "#2E5BBA", "#C2502E", "#1F7A6D", "#7A4FB3", "#B23A48", "#5B6472", "#B8862B"]
    static let oldHighlighterDefaults = ["#FFE07A", "#A9DFBF", "#CDB8F0", "#FFC3A0", "#F5B3C4", "#A8D8F0", "#D8E8A8", "#E8E2D6"]

    /// Complète une liste de couleurs (anciennes préférences à 3 couleurs) jusqu'à 8, sans doublon ;
    /// les anciennes couleurs par défaut, jamais modifiées, deviennent les nouvelles.
    static func filled(_ colors: [String], with defaults: [String]) -> [String] {
        if colors == oldPenDefaults && defaults == penDefaults { return penDefaults }
        if colors == oldHighlighterDefaults && defaults == highlighterDefaults { return highlighterDefaults }
        guard colors.count < 8 else { return colors }
        var out = colors
        for c in defaults where out.count < 8 && !out.contains(c) { out.append(c) }
        return out
    }

    /// Couvertures et dossiers : teintes douces et modernes.
    /// Les 12 couleurs historiques (l'index 0 reste la couleur par défaut).
    static let classicCovers = ["#4F6D8F", "#1F6F5C", "#8FA98A", "#C4704F", "#8A6A55", "#9C8FC9",
                                "#E3A5AE", "#D9A441", "#1F5F66", "#6F7D4E", "#D8C3A0", "#2B3240"]
    static let classicCoverNames = ["Ardoise", "Phtalo", "Sauge", "Terracotta", "Moka", "Lavande",
                                    "Rose poudré", "Ocre", "Pétrole", "Olive", "Sable", "Encre"]
    /// Couleurs de couverture et de dossier par famille : « Classiques », puis la collection Horizons 2026.
    static let coverFamilies: [(name: String, hexes: [String], names: [String])] =
        [("Classiques", classicCovers, classicCoverNames)] +
        Collection2026.coverFamilies.map { ($0.name, $0.hexes, $0.names) }
    static let covers = coverFamilies.flatMap(\.hexes)
    static let coverNames = coverFamilies.flatMap(\.names)
}

@MainActor @Observable
final class PaletteStore {
    static let shared = PaletteStore()
    private let customKey = "palettes.custom"
    private let selectedKey = "palettes.selected"

    static let builtIns: [UserPalette] = [
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A0")!, name: "Encres 2026", colors: Swatches.penDefaults, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A6")!, name: "Surligneurs fluo", colors: Swatches.highlighterDefaults, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A7")!, name: "Surligneurs doux", colors: Swatches.softHighlighters, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!, name: "Essentiels", colors: Swatches.essentials, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!, name: "Terre & nature", colors: Swatches.earth, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A3")!, name: "Pastels calmes", colors: Swatches.pastels, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A4")!, name: "Vif moderne", colors: Swatches.vivid, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A5")!, name: "Nuit", colors: Swatches.night, builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B0")!, name: "Lagune", colors: ["#173E4A","#215B67","#127A75","#3C7762","#597332","#4D668F","#69518E","#9B5363"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!, name: "Minéral", colors: ["#363B43","#536175","#416B75","#527456","#776B3C","#945538","#855363","#65538C"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!, name: "Pierres précieuses", colors: ["#203E80","#176D66","#315F3D","#7652A2","#853A78","#A6324E","#A45225","#896821"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B3")!, name: "Herbier", colors: ["#304A32","#496B43","#4E7462","#637434","#946235","#A34F42","#775C79","#3D6884"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B4")!, name: "Crépuscule", colors: ["#403451","#66529C","#795A92","#A04B72","#8B4055","#496293","#3F7181","#775F52"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B5")!, name: "Épices", colors: ["#543A30","#90502E","#A25922","#836B18","#9C3F36","#843951","#67543B","#596D49"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B6")!, name: "Spectre", colors: ["#C32D49","#B05317","#866A00","#467A28","#007A71","#295DC4","#7543BE","#A52A88"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B7")!, name: "Encre architecte", colors: ["#202631","#3D4756","#535F6C","#67666E","#574D49","#435F60","#3B4D72","#594963"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B8")!, name: "Jardin japonais", colors: ["#41564B","#617343","#28736E","#436B89","#75629D","#A3546D","#9F5C42","#685349"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B9")!, name: "Boréal", colors: ["#253C5A","#365A82","#436D98","#316F86","#217871","#527465","#57628F","#6C547F"], builtIn: true),
        UserPalette(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000BA")!, name: "Encres Nuit claire", colors: ["#E9E7F5","#A9CBF5","#8FE0DC","#A4DBA8","#EAD393","#F0B39C","#F1A7C6","#C7B4F1"], builtIn: true)
    ] + horizons

    /// Collection Horizons 2026 : identifiants fixes (C0…C7), jamais réutilisés.
    private static let horizons: [UserPalette] = {
        let families = Collection2026.inkPalettes + [Collection2026.nightInks, Collection2026.highlighters]
        return families.enumerated().map { i, family in
            UserPalette(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000000C%X", i))!,
                        name: family.name, colors: family.hexes, builtIn: true)
        }
    }()

    private(set) var custom: [UserPalette] = []
    var selectedID: UUID { didSet { UserDefaults.standard.set(selectedID.uuidString, forKey: selectedKey) } }

    var all: [UserPalette] { Self.builtIns + custom }
    var selected: UserPalette { all.first { $0.id == selectedID } ?? Self.builtIns[0] }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: customKey), let list = try? JSONDecoder().decode([UserPalette].self, from: data) { custom = list }
        selectedID = d.string(forKey: selectedKey).flatMap(UUID.init(uuidString:)) ?? Self.builtIns[0].id
    }

    private func save() {
        if let data = try? JSONEncoder().encode(custom) { UserDefaults.standard.set(data, forKey: customKey) }
    }

    @discardableResult
    func create(named name: String, colors: [String] = []) -> UserPalette {
        let p = UserPalette(name: name.isEmpty ? "Ma palette" : name, colors: colors)
        custom.append(p)
        save()
        selectedID = p.id
        return p
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = custom.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        custom[i].name = name
        save()
    }

    func delete(_ id: UUID) {
        custom.removeAll { $0.id == id }
        save()
        if selectedID == id { selectedID = Self.builtIns[0].id }
    }

    func setColors(_ colors: [String], for id: UUID) {
        guard let i = custom.firstIndex(where: { $0.id == id }) else { return }
        custom[i].colors = colors
        save()
    }

    func add(_ hex: String, to id: UUID) {
        guard let i = custom.firstIndex(where: { $0.id == id }), !custom[i].colors.contains(hex) else { return }
        custom[i].colors.append(hex)
        save()
    }

    func remove(_ hex: String, from id: UUID) {
        guard let i = custom.firstIndex(where: { $0.id == id }) else { return }
        custom[i].colors.removeAll { $0 == hex }
        save()
    }
}

/// Curseur d'épaisseur en biseau (fin → épais), avec aperçu du trait en direct.
struct WidthSlider: View {
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let color: Color
    var previewScale: CGFloat = 1
    var precisePreview = false
    private let trackWidth: CGFloat = 240
    private let curve: CGFloat = 1.6           // plus de précision sur les traits fins

    private var t: CGFloat { WidthScale.position(of: value, in: range) }

    var body: some View {
        VStack(spacing: 14) {
            // Aperçu du trait
            Path { p in
                p.move(to: CGPoint(x: 14, y: 26))
                p.addCurve(to: CGPoint(x: 226, y: 26), control1: CGPoint(x: 80, y: -4), control2: CGPoint(x: 160, y: 56))
            }
            .stroke(color, style: StrokeStyle(lineWidth: min(max(value * previewScale, precisePreview ? 0 : 1), 34), lineCap: .round))
            .frame(width: trackWidth, height: 52)

            Text(String(format: value < 10 ? "%.1f pt" : "%.0f pt", value)
                 + (precisePreview ? (value * previewScale > 34 ? " · aperçu réduit" : " · nominal") : ""))
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)

            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                let knobX = t * w
                ZStack(alignment: .leading) {
                    Wedge().fill(Color.secondary.opacity(0.22))
                    Wedge().fill(color.opacity(0.85))
                        .mask(alignment: .leading) { Rectangle().frame(width: max(knobX, 0)) }
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(color, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                        .frame(width: 18 + t * 12, height: 18 + t * 12)
                        .position(x: knobX, y: h / 2)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    value = WidthScale.value(at: v.location.x / w, in: range)
                })
            }
            .frame(width: trackWidth, height: 34)

            HStack {
                Text("Fin").font(.caption2)
                Spacer()
                Text("Épais").font(.caption2)
            }
            .foregroundStyle(.secondary)
            .frame(width: trackWidth)
        }
        .padding(18)
        .sensoryFeedback(.selection, trigger: Int(value * 2))
    }
}

/// Biseau : fin à gauche, épais à droite.
private struct Wedge: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY - 1.5))
        p.addLine(to: CGPoint(x: r.maxX - r.height / 2, y: r.minY + 2))
        p.addQuadCurve(to: CGPoint(x: r.maxX - r.height / 2, y: r.maxY - 2), control: CGPoint(x: r.maxX + 2, y: r.midY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY + 1.5))
        p.closeSubpath()
        return p
    }
}
