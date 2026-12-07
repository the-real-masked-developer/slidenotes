import Foundation
import CoreGraphics

/// Valeurs d'affichage, indépendantes du texte OCR conservé.
enum CaptureDisplayDefaults {
    static let schemaText = false
    static func resolvedSchemaText(notebook: Bool?, device: Bool?) -> Bool {
        notebook ?? device ?? schemaText
    }
}

/// Profil manuel, sans modification de la fréquence matérielle du Pencil.
enum EnergyProfile: String, CaseIterable, Identifiable {
    static let key = "energy.profile"
    case performance, balanced, endurance
    var id: String { rawValue }
    static var stored: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .balanced
    }
    var title: String {
        switch self {
        case .performance: return "Performance"
        case .balanced: return "Équilibré"
        case .endurance: return "Autonomie maximale"
        }
    }
    var sampleInterval: TimeInterval {
        switch self {
        case .performance: return 0
        case .balanced: return 1.0 / 120
        case .endurance: return 1.0 / 60
        }
    }
    var previewFPS: Int { self == .performance ? 120 : 60 }

    /// Une pression significative, une inflexion ou un déplacement important
    /// justifient un échantillon hors cadence. Seuils expérimentaux.
    func keepIntermediate(elapsed: TimeInterval, distance: CGFloat, pressureDelta: CGFloat,
                          turn: CGFloat, tiltDelta: CGFloat) -> Bool {
        sampleInterval == 0 || elapsed >= sampleInterval ||
        distance >= 5 || pressureDelta >= 0.06 || turn >= .pi / 8 || tiltDelta >= 0.12
    }
}

/// Découpe sans perte de caractères, avec préférence pour une frontière de ligne.
enum TextChunks {
    static func split(_ text: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var result: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex, let newline = text[start..<end].lastIndex(of: "\n"),
               text.distance(from: start, to: newline) > limit / 2 {
                end = text.index(after: newline)
            }
            result.append(String(text[start..<end]))
            start = end
        }
        return result
    }
}

