import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

enum EditorTool: String, CaseIterable {
    case hand, pen, highlighter, eraser, lasso, text

    var icon: String {
        switch self {
        case .hand: return "hand.raised"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .text: return "textformat.abc"
        }
    }
    var label: String {
        switch self {
        case .hand: return "Naviguer"
        case .pen: return "Stylo"
        case .highlighter: return "Surligneur"
        case .eraser: return "Gomme"
        case .lasso: return "Lasso"
        case .text: return "Texte"
        }
    }
    /// Bulle d'aide (appui long).
    var tip: String {
        switch self {
        case .hand: return "Faire défiler et zoomer au doigt, sans rien écrire."
        case .pen: return "Écrire et dessiner. Touche à nouveau pour afficher ou masquer la barre du stylo (type, couleurs, épaisseurs)."
        case .highlighter: return "Surligner en transparence, avec stabilisation et « lignes droites »."
        case .eraser: return "Effacer une partie du trait (partielle) ou le trait entier."
        case .lasso: return "Entourer pour sélectionner, déplacer et redimensionner (libre ou rectangle)."
        case .text: return "Toucher la page pour ajouter une zone de texte."
        }
    }
}

/// Types d'écriture proposés (l'ancien « crayon » enregistré est relu comme « bille »).
enum PenStyle: String, CaseIterable, Identifiable {
    case ballpoint, fountain, brush
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ballpoint: return "Stylo bille"
        case .fountain: return "Stylo plume"
        case .brush: return "Stylo pinceau"
        }
    }
    var detail: String {
        switch self {
        case .ballpoint: return "Trait régulier et net, idéal pour écrire vite."
        case .fountain: return "Trait qui varie avec l'angle et la pression."
        case .brush: return "Trait souple qui s'épaissit en appuyant."
        }
    }
    var icon: String {
        switch self {
        case .ballpoint: return "pencil.tip"
        case .fountain: return "pencil.and.outline"
        case .brush: return "paintbrush.pointed"
        }
    }
    var inkType: PKInk.InkType {
        switch self {
        case .ballpoint: return .monoline
        case .fountain: return .fountainPen
        case .brush: return .pen
        }
    }
}

/// Choix local du moteur, indépendant du format d'encre enregistré.
enum PenEngineChoice: String, CaseIterable, Identifiable {
    case native, gpenT
    var id: String { rawValue }
    var label: String {
        switch self {
        case .native: return "Natif"
        case .gpenT: return "GPen T"
        }
    }
}

/// Lasso : à main levée ou rectangle.
enum LassoShape: String, CaseIterable, Identifiable {
    case freehand, rectangle
    var id: String { rawValue }
    var label: String { self == .freehand ? "Libre" : "Rectangle" }
    var icon: String { self == .freehand ? "lasso" : "rectangle.dashed" }
}


/// Mode texte imposé par une page clavier, distinct du choix explicite de l'outil Texte.
/// Une suite de pages clavier ne remplace jamais l'outil de retour.
struct KeyboardPageToolState {
    private(set) var returnTool: EditorTool?

    mutating func transition(isKeyboard: Bool, tool: EditorTool) -> EditorTool? {
        if isKeyboard {
            guard returnTool == nil else { return nil }
            returnTool = tool
            return .text
        }
        guard let restore = returnTool else { return nil }
        returnTool = nil
        return restore
    }
}
