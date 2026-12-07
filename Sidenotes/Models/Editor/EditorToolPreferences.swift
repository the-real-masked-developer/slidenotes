import SwiftUI
import PencilKit
import UIKit
import Observation

/// Préférences d'outil indépendantes du carnet. Les vues continuent à utiliser
/// les propriétés de façade de NotebookEditorModel, mais les clés et migrations
/// appartiennent exclusivement à ce composant.
@MainActor @Observable
final class EditorToolPreferences {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loadingToolPrefs = false

    static let standardPenWidths: [CGFloat] = [0.5, 1.2, 2, 3.5]
    static let standardHighlighterWidths: [CGFloat] = [5, 14, 20, 30]

    static func gpenRange(_ style: PenStyle) -> ClosedRange<CGFloat> {
        switch style {
        case .ballpoint: return GPenTMath.nominalRange(.ball)
        case .fountain: return GPenTMath.nominalRange(.fountain)
        case .brush: return GPenTMath.nominalRange(.brush)
        }
    }
    static func gpenDefaults(_ style: PenStyle) -> [CGFloat] {
        switch style {
        case .ballpoint: return [0.6, 1.2, 2.2, 4]
        case .fountain: return [0.6, 1.5, 3, 5]
        case .brush: return [0.6, 2.5, 5, 9]
        }
    }

    var penStyle: PenStyle = .ballpoint { didSet { persist(penStyle.rawValue, key: "tool.penStyle") } }
    var penStabilization: Double = 0.45 { didSet { persist(penStabilization, key: "tool.penStab") } }
    var highlighterStabilization: Double = 0.5 { didSet { persist(highlighterStabilization, key: "tool.hlStab") } }
    var highlighterStraight = false { didSet { persist(highlighterStraight, key: "tool.hlStraight") } }
    var highlighterOpacity: Double = 0.4 { didSet { persist(highlighterOpacity, key: "tool.hlOpacity") } }
    var lassoShape: LassoShape = .freehand { didSet { persist(lassoShape.rawValue, key: "tool.lassoShape") } }
    var gpenWidths: [String: [CGFloat]] = [:] { didSet { persist(gpenWidths.mapValues { $0.map(Double.init) }, key: "tool.gpenWidths") } }
    var penStraight = false { didSet { persist(penStraight, key: "tool.penStraight") } }
    var penColors = Swatches.penDefaults { didSet { persist(penColors, key: "tool.penColors") } }
    var penColorIndex = 0 { didSet { persist(penColorIndex, key: "tool.penColorIndex") } }
    var penWidths: [CGFloat] = EditorToolPreferences.standardPenWidths { didSet { persist(penWidths.map(Double.init), key: "tool.penWidths") } }
    var penWidthIndex = 1 { didSet { persist(penWidthIndex, key: "tool.penWidthIndex") } }
    var highlighterColors = Swatches.highlighterDefaults { didSet { persist(highlighterColors, key: "tool.hlColors") } }
    var highlighterColorIndex = 0 { didSet { persist(highlighterColorIndex, key: "tool.hlColorIndex") } }
    var highlighterWidths: [CGFloat] = EditorToolPreferences.standardHighlighterWidths { didSet { persist(highlighterWidths.map(Double.init), key: "tool.hlWidths") } }
    var highlighterWidthIndex = 1 { didSet { persist(highlighterWidthIndex, key: "tool.hlWidthIndex") } }
    var eraserPartial = true { didSet { persist(eraserPartial, key: "tool.eraserPartial") } }
    var eraserWidths: [CGFloat] = [8, 20, 40] { didSet { persist(eraserWidths.map(Double.init), key: "tool.eraserWidths") } }
    var eraserWidthIndex = 1 { didSet { persist(eraserWidthIndex, key: "tool.eraserWidthIndex") } }
    var shapeSnap = true { didSet { persist(shapeSnap, key: "tool.shapeSnap") } }
    var penPaletteID: UUID? { didSet { persist(penPaletteID?.uuidString, key: "tool.penPalette") } }
    var highlighterPaletteID: UUID? { didSet { persist(highlighterPaletteID?.uuidString, key: "tool.hlPalette") } }

    var fingerDrawing: Bool { didSet { persist(fingerDrawing, key: "fingerDrawing") } }
    var pencilSeen: Bool { didSet { persist(pencilSeen, key: "pencilSeen") } }
    var showHandTool: Bool { fingerDrawing && !pencilSeen }

    var activePenWidths: [CGFloat] {
        get { gpenWidths[penStyle.rawValue] ?? Self.gpenDefaults(penStyle) }
        set { gpenWidths[penStyle.rawValue] = newValue }
    }

    func smoothing(for tool: EditorTool) -> Double {
        switch tool {
        case .highlighter: return highlighterStabilization
        case .pen: return penStabilization
        default: return 0
        }
    }

    func straight(for tool: EditorTool) -> Bool { tool == .highlighter ? highlighterStraight : penStraight }

    init(defaults: UserDefaults = .standard, defaultFingerDrawing: Bool = false) {
        self.defaults = defaults
        self.fingerDrawing = defaults.object(forKey: "fingerDrawing") as? Bool ?? defaultFingerDrawing
        self.pencilSeen = defaults.bool(forKey: "pencilSeen")
        load()
    }

    private func persist(_ value: Any?, key: String) {
        guard !loadingToolPrefs else { return }
        PreferenceWriter.setIfChanged(value, key: key, in: defaults)
    }

    private func saveAllAfterMigration() {
        guard !loadingToolPrefs else { return }
        let d = defaults
        PreferenceWriter.setIfChanged(penStyle.rawValue, key: "tool.penStyle", in: d)
        PreferenceWriter.setIfChanged(penColors, key: "tool.penColors", in: d)
        PreferenceWriter.setIfChanged(penColorIndex, key: "tool.penColorIndex", in: d)
        PreferenceWriter.setIfChanged(penWidthIndex, key: "tool.penWidthIndex", in: d)
        PreferenceWriter.setIfChanged(highlighterColors, key: "tool.hlColors", in: d)
        PreferenceWriter.setIfChanged(highlighterColorIndex, key: "tool.hlColorIndex", in: d)
        PreferenceWriter.setIfChanged(highlighterWidthIndex, key: "tool.hlWidthIndex", in: d)
        PreferenceWriter.setIfChanged(eraserPartial, key: "tool.eraserPartial", in: d)
        PreferenceWriter.setIfChanged(eraserWidthIndex, key: "tool.eraserWidthIndex", in: d)
        PreferenceWriter.setIfChanged(shapeSnap, key: "tool.shapeSnap", in: d)
        PreferenceWriter.setIfChanged(penStabilization, key: "tool.penStab", in: d)
        PreferenceWriter.setIfChanged(true, key: "tool.penEngine", in: d)
        PreferenceWriter.setIfChanged(PenEngineChoice.gpenT.rawValue, key: "tool.penEngineChoice", in: d)
        PreferenceWriter.setIfChanged(gpenWidths.mapValues { $0.map(Double.init) }, key: "tool.gpenWidths", in: d)
        PreferenceWriter.setIfChanged(penStraight, key: "tool.penStraight", in: d)
        PreferenceWriter.setIfChanged(highlighterStabilization, key: "tool.hlStab", in: d)
        PreferenceWriter.setIfChanged(highlighterStraight, key: "tool.hlStraight", in: d)
        PreferenceWriter.setIfChanged(highlighterOpacity, key: "tool.hlOpacity", in: d)
        PreferenceWriter.setIfChanged(lassoShape.rawValue, key: "tool.lassoShape", in: d)
        PreferenceWriter.setIfChanged(true, key: "tool.v2", in: d)
        PreferenceWriter.setIfChanged(penPaletteID?.uuidString, key: "tool.penPalette", in: d)
        PreferenceWriter.setIfChanged(highlighterPaletteID?.uuidString, key: "tool.hlPalette", in: d)
        PreferenceWriter.setIfChanged(penWidths.map(Double.init), key: "tool.penWidths", in: d)
        PreferenceWriter.setIfChanged(highlighterWidths.map(Double.init), key: "tool.hlWidths", in: d)
        PreferenceWriter.setIfChanged(eraserWidths.map(Double.init), key: "tool.eraserWidths", in: d)
    }

    private func load() {
        loadingToolPrefs = true
        defer { loadingToolPrefs = false; saveAllAfterMigration() }
        let d = defaults
        let rawGPen = d.dictionary(forKey: "tool.gpenWidths") as? [String: [Double]] ?? [:]
        let wasFive = !d.bool(forKey: "tool.widths4")
        let oldPenIndex = max(0, min(4, d.integer(forKey: "tool.penWidthIndex") + (d.bool(forKey: "tool.widths5") ? 0 : 1)))
        let oldHLIndex = max(0, min(4, d.integer(forKey: "tool.hlWidthIndex") + (d.bool(forKey: "tool.widths5") ? 0 : 1)))
        let removePen = GPenTMath.removedPresetIndex(active: oldPenIndex)
        let removeHL = GPenTMath.removedPresetIndex(active: oldHLIndex)
        if wasFive {
            // Les anciennes préférences personnalisées restent récupérables.
            PreferenceWriter.setIfChanged(rawGPen, key: "tool.backup5.gpenWidths", in: d)
            if let a = d.array(forKey: "tool.penWidths") { PreferenceWriter.setIfChanged(a, key: "tool.backup5.penWidths", in: d) }
            if let a = d.array(forKey: "tool.hlWidths") { PreferenceWriter.setIfChanged(a, key: "tool.backup5.hlWidths", in: d) }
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
            PreferenceWriter.setIfChanged(true, key: "tool.hlFluo59", in: d)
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
            PreferenceWriter.setIfChanged(true, key: "tool.widthScale59", in: d)
        } else if d.object(forKey: "tool.penWidthIndex") != nil {
            let i = d.integer(forKey: "tool.penWidthIndex")
            penWidthIndex = max(0, min(wasFive ? oldPenIndex - (oldPenIndex > removePen ? 1 : 0) : i, penWidths.count - 1))
        }
        if newScale, d.object(forKey: "tool.hlWidthIndex") != nil {
            let i = d.integer(forKey: "tool.hlWidthIndex")
            highlighterWidthIndex = max(0, min(wasFive ? oldHLIndex - (oldHLIndex > removeHL ? 1 : 0) : i, highlighterWidths.count - 1))
        }
        PreferenceWriter.setIfChanged(true, key: "tool.widths5", in: d)
        PreferenceWriter.setIfChanged(true, key: "tool.widths4", in: d)
        if v2 { eraserPartial = d.object(forKey: "tool.eraserPartial") as? Bool ?? true }
        if d.object(forKey: "tool.eraserWidthIndex") != nil { eraserWidthIndex = min(d.integer(forKey: "tool.eraserWidthIndex"), 2) }
        shapeSnap = d.object(forKey: "tool.shapeSnap") as? Bool ?? true
    }

    /// Encre du moteur maison : bille (trait régulier), plume (pression et inclinaison),
    /// surligneur à pointe ronde et transparente (comme GoodNotes).
    func engineInk(for tool: EditorTool) -> (type: PKInk.InkType, color: UIColor, width: CGFloat)? {
        switch tool {
        case .pen:
            // Rendu final : encre « stylo » de PencilKit, avec l'épaisseur de chaque point calculée par le moteur
            // (bille régulière, plume selon l'angle, pinceau selon l'appui).
            return (penStyle == .ballpoint ? .monoline : .pen, UIColor(Color(hex: penColors[penColorIndex])), activePenWidths[penWidthIndex])
        case .highlighter:
            // Surligneur affiché en mode « produit » : couleur bien vive sur le papier, l'encre dessous reste foncée
            // (juste teintée) et parfaitement lisible.
            let color = UIColor(Color(hex: highlighterColors[highlighterColorIndex])).withAlphaComponent(CGFloat(highlighterOpacity))
            return (.monoline, color, highlighterWidths[highlighterWidthIndex])
        default:
            return nil
        }
    }


}
