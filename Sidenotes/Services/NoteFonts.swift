import SwiftUI
import UIKit

/// Polices soigneusement choisies (toutes intégrées à iOS : rien à télécharger),
/// pour le titre des couvertures et l'écriture au clavier.
struct NoteFont: Identifiable, Hashable {
    let id: String          // « system », « system-rounded », « system-serif » ou nom de famille iOS
    let label: String
    let detail: String
}

enum NoteFonts {
    static let curated: [NoteFont] = [
        NoteFont(id: "system", label: "SF Pro", detail: "Moderne et très lisible"),
        NoteFont(id: "system-rounded", label: "SF Rounded", detail: "Douce et arrondie"),
        NoteFont(id: "system-serif", label: "New York", detail: "Élégante, façon livre"),
        NoteFont(id: "Avenir Next", label: "Avenir Next", detail: "Géométrique et claire"),
        NoteFont(id: "Charter", label: "Charter", detail: "Sérieuse, idéale pour les longs textes"),
        NoteFont(id: "Iowan Old Style", label: "Iowan", detail: "Classique et chaleureuse"),
        NoteFont(id: "Georgia", label: "Georgia", detail: "Intemporelle"),
        NoteFont(id: "Palatino", label: "Palatino", detail: "Raffinée, très lisible"),
        NoteFont(id: "Baskerville", label: "Baskerville", detail: "Littéraire"),
        NoteFont(id: "Gill Sans", label: "Gill Sans", detail: "Humaniste, à l'anglaise"),
        NoteFont(id: "Futura", label: "Futura", detail: "Graphique, pour les titres"),
        NoteFont(id: "Optima", label: "Optima", detail: "Fine et lumineuse"),
        NoteFont(id: "Didot", label: "Didot", detail: "Contrastée, façon magazine"),
        NoteFont(id: "Noteworthy", label: "Noteworthy", detail: "Manuscrite, comme un carnet"),
    ]

    /// Catalogue local Apple, sans téléchargement ni dépendance réseau.
    static let all: [NoteFont] = {
        let known = Set(curated.map(\.id))
        let extra = UIFont.familyNames.filter { !known.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { NoteFont(id: $0, label: $0, detail: "Police de l’appareil") }
        return curated + extra
    }()

    static let defaultID = "system"

    static func label(_ id: String?) -> String { all.first { $0.id == (id ?? defaultID) }?.label ?? (id ?? "SF Pro") }

    static func uiFont(_ id: String?, size: CGFloat, bold: Bool = false, italic: Bool = false) -> UIFont {
        let key = id ?? defaultID
        var base: UIFont
        switch key {
        case "system", "system-rounded", "system-serif":
            base = .systemFont(ofSize: size)
            let design: UIFontDescriptor.SystemDesign = key == "system-rounded" ? .rounded : (key == "system-serif" ? .serif : .default)
            if let d = base.fontDescriptor.withDesign(design) { base = UIFont(descriptor: d, size: size) }
        default:
            let d = UIFontDescriptor(fontAttributes: [.family: key])
            base = UIFont(descriptor: d, size: size)
            if base.familyName != key { base = .systemFont(ofSize: size) }   // police absente : repli système
        }
        var traits = base.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if let d = base.fontDescriptor.withSymbolicTraits(traits) { return UIFont(descriptor: d, size: size) }
        return base
    }

    static func font(_ id: String?, size: CGFloat, bold: Bool = false) -> Font {
        Font(uiFont(id, size: size, bold: bold) as CTFont)
    }
}
