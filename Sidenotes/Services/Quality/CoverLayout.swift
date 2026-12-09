import Foundation
import CoreGraphics

/// Couverture : étiquette du titre réellement utilisée et couleur du texte (règles testées en CI).
enum CoverLayout {
    /// Collection Studio (validée) puis collection Horizons 2026 (validée le 09/12/2026, `Collection2026`).
    static let studioLabels: [String] = ["cartouche", "finePill"]
    static let studioStyles: [String] = ["edition", "silence", "colophon", "intervalle"]
    static let labels: [String] = ["card", "capsule", "tag", "ribbon", "outline", "none"] + studioLabels + Collection2026.labels
    static let styles: [String] = ["classic", "minimal", "band", "framed", "gradient", "notebook"] + studioStyles + Collection2026.styles

    /// Rayon de 5 px sur la vignette de référence HTML de 190 px.
    static func studioCartoucheRadius(width: CGFloat) -> CGFloat { width * 5 / 190 }

    static func studioLightText(_ hex: String) -> Bool {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard raw.count == 6, let rgb = UInt32(raw, radix: 16) else { return true }
        func channel(_ shift: UInt32) -> Double {
            let v = Double((rgb >> shift) & 255) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0) <= 0.37
    }

    /// Étiquette de chaque style quand on n'en choisit pas (« Auto »).
    static func styleDefault(_ style: String?) -> String {
        switch style ?? "classic" {
        case "classic", "notebook": return "card"
        case "minimal", "band", "framed", "gradient", "edition", "silence", "colophon", "intervalle": return "none"
        case let s where Collection2026.styles.contains(s): return "none"
        default: return "card"
        }
    }

    /// Étiquette affichée : celle choisie si elle est connue, sinon celle du style (ancien fichier, valeur inconnue).
    static func label(style: String?, chosen: String?) -> String {
        if let chosen, labels.contains(chosen) { return chosen }
        return styleDefault(style)
    }

    /// Le titre est-il posé directement sur la couleur du carnet (texte blanc) ? Sinon : sur le papier
    /// (étiquette pleine, ou style à fond papier) avec un texte foncé — clair si le papier est « Nuit ».
    static func titleOnColor(style: String?, label: String) -> Bool {
        guard label == "none" || label == "outline" || label == "finePill" || Collection2026.unfilledLabels.contains(label) else { return false }
        return !["framed", "edition", "intervalle"].contains(style ?? "classic") && !Collection2026.paperStyles.contains(style ?? "classic")
    }

    /// Couleur du texte : clair sur la couleur du carnet ou sur un papier sombre, foncé sinon.
    static func lightText(style: String?, label: String, darkPaper: Bool) -> Bool {
        label != "cartouche" && (titleOnColor(style: style, label: label) || darkPaper)
    }
}


