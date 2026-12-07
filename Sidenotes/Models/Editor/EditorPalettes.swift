import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Couleurs rapides et palettes

    /// Remplace toutes les couleurs rapides par celles d'une palette.
    func applyPalette(_ p: UserPalette, highlighter: Bool) {
        guard !p.colors.isEmpty else { return }
        if highlighter {
            highlighterColors = p.colors; highlighterColorIndex = 0; highlighterPaletteID = p.id
        } else {
            penColors = p.colors; penColorIndex = 0; penPaletteID = p.id
        }
    }

    /// Modifie les couleurs rapides. Une palette intégrée n'est jamais modifiée : une palette personnelle est créée
    /// (copie) ; une palette personnelle est modifiée directement.
    func editQuickColors(highlighter: Bool, _ change: (inout [String]) -> Void) {
        var colors = highlighter ? highlighterColors : penColors
        change(&colors)
        guard !colors.isEmpty else { return }
        let palettes = PaletteStore.shared
        let currentID = highlighter ? highlighterPaletteID : penPaletteID
        if let id = currentID, palettes.custom.contains(where: { $0.id == id }) {
            palettes.setColors(colors, for: id)
        } else {
            let n = palettes.custom.count + 1
            let p = palettes.create(named: "Ma palette \(n)", colors: colors)
            if highlighter { highlighterPaletteID = p.id } else { penPaletteID = p.id }
        }
        if highlighter {
            highlighterColors = colors
            highlighterColorIndex = min(highlighterColorIndex, colors.count - 1)
        } else {
            penColors = colors
            penColorIndex = min(penColorIndex, colors.count - 1)
        }
    }

    /// Réorganise les couleurs rapides (glisser-déposer) ; la couleur choisie reste choisie.
    func moveQuickColor(from: Int, to: Int, highlighter: Bool) {
        let list = highlighter ? highlighterColors : penColors
        guard from != to, list.indices.contains(from), list.indices.contains(to) else { return }
        let selectedIndex = highlighter ? highlighterColorIndex : penColorIndex
        let selectedHex = list[selectedIndex]
        editQuickColors(highlighter: highlighter) { c in
            let x = c.remove(at: from)
            c.insert(x, at: to)
        }
        let now = highlighter ? highlighterColors : penColors
        let newIndex = selectedIndex == from ? to : (now.firstIndex(of: selectedHex) ?? 0)
        if highlighter { highlighterColorIndex = newIndex } else { penColorIndex = newIndex }
    }

}
