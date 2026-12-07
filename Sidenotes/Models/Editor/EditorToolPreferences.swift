import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Préférences d'outils

    func savePrefs() {
        guard !loadingToolPrefs else { return }
        let d = UserDefaults.standard
        d.set(penStyle.rawValue, forKey: "tool.penStyle")
        d.set(penColors, forKey: "tool.penColors")
        d.set(penColorIndex, forKey: "tool.penColorIndex")
        d.set(penWidthIndex, forKey: "tool.penWidthIndex")
        d.set(highlighterColors, forKey: "tool.hlColors")
        d.set(highlighterColorIndex, forKey: "tool.hlColorIndex")
        d.set(highlighterWidthIndex, forKey: "tool.hlWidthIndex")
        d.set(eraserPartial, forKey: "tool.eraserPartial")
        d.set(eraserWidthIndex, forKey: "tool.eraserWidthIndex")
        d.set(shapeSnap, forKey: "tool.shapeSnap")
        d.set(penStabilization, forKey: "tool.penStab")
        d.set(penEngineOn, forKey: "tool.penEngine")
        d.set(penEngine.rawValue, forKey: "tool.penEngineChoice")
        d.set(gpenWidths.mapValues { $0.map(Double.init) }, forKey: "tool.gpenWidths")
        d.set(penStraight, forKey: "tool.penStraight")
        d.set(highlighterStabilization, forKey: "tool.hlStab")
        d.set(highlighterStraight, forKey: "tool.hlStraight")
        d.set(highlighterOpacity, forKey: "tool.hlOpacity")
        d.set(lassoShape.rawValue, forKey: "tool.lassoShape")
        d.set(true, forKey: "tool.v2")
        d.set(penPaletteID?.uuidString, forKey: "tool.penPalette")
        d.set(highlighterPaletteID?.uuidString, forKey: "tool.hlPalette")
        d.set(penWidths.map(Double.init), forKey: "tool.penWidths")
        d.set(highlighterWidths.map(Double.init), forKey: "tool.hlWidths")
        d.set(eraserWidths.map(Double.init), forKey: "tool.eraserWidths")
    }

    func loadPrefs() {
        loadingToolPrefs = true
        defer { loadingToolPrefs = false; savePrefs() }
        let d = UserDefaults.standard
        let rawGPen = d.dictionary(forKey: "tool.gpenWidths") as? [String: [Double]] ?? [:]
        let wasFive = !d.bool(forKey: "tool.widths4")
        let oldPenIndex = max(0, min(4, d.integer(forKey: "tool.penWidthIndex") + (d.bool(forKey: "tool.widths5") ? 0 : 1)))
        let oldHLIndex = max(0, min(4, d.integer(forKey: "tool.hlWidthIndex") + (d.bool(forKey: "tool.widths5") ? 0 : 1)))
        let removePen = GPenTMath.removedPresetIndex(active: oldPenIndex)
        let removeHL = GPenTMath.removedPresetIndex(active: oldHLIndex)
        if wasFive {
            // Les anciennes préférences personnalisées restent récupérables.
            d.set(rawGPen, forKey: "tool.backup5.gpenWidths")
            if let a = d.array(forKey: "tool.penWidths") { d.set(a, forKey: "tool.backup5.penWidths") }
            if let a = d.array(forKey: "tool.hlWidths") { d.set(a, forKey: "tool.backup5.hlWidths") }
        }
        var storedGPenWidths: [String: [CGFloat]] = [:]
        for style in PenStyle.allCases {
            if let values = rawGPen[style.rawValue], (4...5).contains(values.count), values.allSatisfy({ $0.isFinite }) {
                let r = Self.gpenRange(style)
                let bounded = values.map { min(max(CGFloat($0), r.lowerBound), r.upperBound) }
                storedGPenWidths[style.rawValue] = GPenTMath.fourPresets(bounded, removing: removePen)
            }
        }
        // v2 : nouvelles valeurs par défaut (bille, gomme partielle, 8 couleurs) appliquées une fois.
        let v2 = d.bool(forKey: "tool.v2")
        if v2, let s = d.string(forKey: "tool.penStyle").flatMap(PenStyle.init(rawValue:)) { penStyle = s }
        if let l = d.string(forKey: "tool.lassoShape").flatMap(LassoShape.init(rawValue:)) { lassoShape = l }
        if d.object(forKey: "tool.penStab") != nil { penStabilization = d.double(forKey: "tool.penStab") }
        // Les anciennes préférences de moteur, y compris Natif, migrent vers GPen T.
        gpenWidths = storedGPenWidths
        penStraight = d.bool(forKey: "tool.penStraight")
        if d.object(forKey: "tool.hlStab") != nil { highlighterStabilization = d.double(forKey: "tool.hlStab") }
        highlighterStraight = d.bool(forKey: "tool.hlStraight")
        if d.object(forKey: "tool.hlOpacity") != nil {
            let opacity = d.double(forKey: "tool.hlOpacity")
            if opacity.isFinite { highlighterOpacity = min(0.85, max(0.1, opacity)) }
        }
        penPaletteID = d.string(forKey: "tool.penPalette").flatMap(UUID.init(uuidString:))
        highlighterPaletteID = d.string(forKey: "tool.hlPalette").flatMap(UUID.init(uuidString:))
        // Les anciennes couleurs par défaut sont remplacées ; les couleurs choisies sont gardées et complétées jusqu'à 8.
        if let c = d.stringArray(forKey: "tool.penColors"), !c.isEmpty, c != ["#1C1C1E", "#0A5BD7", "#D7263D"] {
            penColors = Swatches.filled(c, with: Swatches.penDefaults)
        }
        if !d.bool(forKey: "tool.hlFluo59") {
            // v1.0.59 : surligneurs fluo, une fois (les pastels restent dans la palette « Surligneurs doux »).
            d.set(true, forKey: "tool.hlFluo59")
            highlighterColors = Swatches.highlighterDefaults
            highlighterPaletteID = nil
        } else if let c = d.stringArray(forKey: "tool.hlColors"), !c.isEmpty, c != ["#FFE45C", "#8CE07A", "#7CCBFF"] {
            highlighterColors = Swatches.filled(c, with: Swatches.highlighterDefaults)
        }
        func widths(_ key: String) -> [CGFloat]? {
            guard let a = d.array(forKey: key) as? [Double], a.count >= 3 else { return nil }
            var w = a.map { CGFloat($0) }
            // Anciennes préférences à 3 épaisseurs → 5 (une plus fine, une plus épaisse ; les tiennes sont gardées).
            if w.count == 3, key != "tool.eraserWidths" { w = [max(w[0] * 0.5, 0.2)] + w + [w[2] * 1.6] }
            if key != "tool.eraserWidths" {
                w = GPenTMath.fourPresets(w, removing: key == "tool.hlWidths" ? removeHL : removePen)
            }
            let expected = key == "tool.eraserWidths" ? 3 : 4
            guard w.count == expected, w.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            return w
        }
        // v1.0.59 : nouvelle échelle commune des épaisseurs (les anciennes valeurs n'avaient pas le même sens).
        let newScale = d.bool(forKey: "tool.widthScale59")
        if newScale, let w = widths("tool.penWidths") { penWidths = w }
        if newScale, let w = widths("tool.hlWidths") { highlighterWidths = w }
        if let w = widths("tool.eraserWidths") { eraserWidths = w }
        penColorIndex = min(d.integer(forKey: "tool.penColorIndex"), penColors.count - 1)
        highlighterColorIndex = min(d.integer(forKey: "tool.hlColorIndex"), highlighterColors.count - 1)
        if !newScale {
            penWidthIndex = 1; highlighterWidthIndex = 1
            d.set(true, forKey: "tool.widthScale59")
        } else if d.object(forKey: "tool.penWidthIndex") != nil {
            let i = d.integer(forKey: "tool.penWidthIndex")
            penWidthIndex = max(0, min(wasFive ? oldPenIndex - (oldPenIndex > removePen ? 1 : 0) : i, penWidths.count - 1))
        }
        if newScale, d.object(forKey: "tool.hlWidthIndex") != nil {
            let i = d.integer(forKey: "tool.hlWidthIndex")
            highlighterWidthIndex = max(0, min(wasFive ? oldHLIndex - (oldHLIndex > removeHL ? 1 : 0) : i, highlighterWidths.count - 1))
        }
        d.set(true, forKey: "tool.widths5")
        d.set(true, forKey: "tool.widths4")
        if v2 { eraserPartial = d.object(forKey: "tool.eraserPartial") as? Bool ?? true }
        if d.object(forKey: "tool.eraserWidthIndex") != nil { eraserWidthIndex = min(d.integer(forKey: "tool.eraserWidthIndex"), 2) }
        shapeSnap = d.object(forKey: "tool.shapeSnap") as? Bool ?? true
    }
}
