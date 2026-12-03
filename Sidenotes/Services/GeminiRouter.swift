import Foundation

/// Choix automatique entre Gemini Flash et Flash-Lite selon la complexité de la tâche,
/// pour préserver le quota gratuit (≈ 20 requêtes/jour en Flash, ≈ 500 en Flash-Lite, relevés d'octobre 2026)
/// sans dégrader la qualité pédagogique.
@MainActor
enum GeminiRouter {
    enum Mode: String, CaseIterable, Identifiable {
        case auto, lite, flash, manual
        var id: String { rawValue }
        var label: String {
            switch self {
            case .auto: return "Automatique (recommandé)"
            case .lite: return "Toujours Flash-Lite"
            case .flash: return "Toujours Flash"
            case .manual: return "Modèle choisi ci-dessous"
            }
        }
    }

    enum Tier: String { case lite, flash
        var label: String { self == .lite ? "Flash-Lite" : "Flash" }
        var dailyBudget: Int { self == .lite ? 500 : 20 }
    }

    /// Ce que l'IA doit faire (sert à estimer la complexité).
    enum Job {
        case sideNotes(slideText: String)
        case action(AIResult.Kind, slideText: String, question: String?)
        case flashcards(contentLength: Int, count: Int)
    }

    struct Choice {
        let model: String
        let tier: Tier?            // nil en mode « modèle choisi »
        let reason: String
        var note: String { "Gemini \(tier?.label ?? model) · \(reason)" }
    }

    static let modeKey = "geminiRouting"
    static let githubFallbackKey = "gemini.allowGitHubFallback"
    static var allowsGitHubFallback: Bool { UserDefaults.standard.bool(forKey: githubFallbackKey) }
    static var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .auto }

    // MARK: Complexité

    static func hasDiagram(_ text: String) -> Bool {
        guard let r = text.range(of: TextRecognizer.diagramMarker) else { return false }
        return text[r.upperBound...].split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count >= 3
    }

    static func hasExercise(_ text: String) -> Bool {
        let t = text.lowercased()
        let words = ["exercice", "exercise", "question", "calcul", "calculate", "résou", "solve", "qcm", "quiz",
                     "vrai ou faux", "true or false", "compute", "détermin", "determine", "démontr", "prove", "cas clinique", "case study"]
        if words.contains(where: { t.contains($0) }) { return true }
        return text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasSuffix("?") }
    }

    static func needs(_ job: Job) -> (Tier, String) {
        switch job {
        case .sideNotes(let text):
            if hasDiagram(text) { return (.flash, "schéma détecté") }
            if hasExercise(text) { return (.flash, "exercice à corriger") }
            return (.lite, "diapo textuelle")
        case .action(let kind, let text, let question):
            switch kind {
            case .describe: return hasDiagram(text) ? (.flash, "schéma à décrire") : (.lite, "description simple")
            case .question:
                let q = (question ?? "").lowercased()
                let deep = ["pourquoi", "why", "démontr", "calcul", "compar", "mécanisme", "mechanism"].contains { q.contains($0) }
                return deep || q.count > 220 ? (.flash, "question de raisonnement") : (.lite, "question simple")
            default: return (.lite, "tâche textuelle")
            }
        case .flashcards(let length, let count):
            return length > 8_000 || count > 30 ? (.flash, "gros volume de cours") : (.lite, "paquet standard")
        }
    }

    // MARK: Modèles (les plus récents du catalogue, sinon alias « -latest » de Google)

    static func model(for tier: Tier) -> String {
        let list = ModelCatalog.shared.list(.gemini, .text).map(\.id)
            .filter { !$0.contains("preview") && !$0.contains("exp") && !$0.contains("image") }
        let pick: String?
        switch tier {
        case .lite: pick = list.first { $0.contains("flash-lite") }
        case .flash: pick = list.first { $0.contains("flash") && !$0.contains("lite") }
        }
        return pick ?? (tier == .lite ? "gemini-flash-lite-latest" : "gemini-flash-latest")
    }

    static func fallbacks(for tier: Tier) -> [String] {
        tier == .lite ? ["gemini-flash-lite-latest", "gemini-2.5-flash-lite", "gemini-2.0-flash-lite"]
                      : ["gemini-flash-latest", "gemini-2.5-flash", "gemini-2.0-flash"]
    }

    // MARK: Choix

    static func choose(_ job: Job) -> Choice {
        switch mode {
        case .lite: return Choice(model: model(for: .lite), tier: .lite, reason: "réglage « toujours Flash-Lite »")
        case .flash: return Choice(model: model(for: .flash), tier: .flash, reason: "réglage « toujours Flash »")
        case .manual:
            let m = UserDefaults.standard.string(forKey: SettingsKeys.geminiModel) ?? SettingsKeys.defaultGeminiModel
            return Choice(model: m, tier: nil, reason: "modèle choisi")
        case .auto:
            let (tier, reason) = needs(job)
            if tier == .flash, exhausted(.flash) || used(.flash) >= Tier.flash.dailyBudget - 2 {
                return Choice(model: model(for: .lite), tier: .lite, reason: "\(reason), quota Flash du jour préservé")
            }
            if tier == .lite, exhausted(.lite), !exhausted(.flash) {
                return Choice(model: model(for: .flash), tier: .flash, reason: "limite Flash-Lite temporaire")
            }
            return Choice(model: model(for: tier), tier: tier, reason: reason)
        }
    }

    /// Autre modèle à essayer quand le quota du premier est épuisé (erreur 429).
    static func alternative(to choice: Choice) -> Choice? {
        guard mode == .auto, let tier = choice.tier else { return nil }
        let other: Tier = tier == .flash ? .lite : .flash
        guard !exhausted(other) else { return nil }
        return Choice(model: model(for: other), tier: other, reason: "limite \(tier.label) rencontrée")
    }

    // MARK: Compteurs du jour (remise à zéro à minuit, heure du Pacifique, comme chez Google)

    private static var dayKey: String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        let c = cal.dateComponents([.year, .month, .day], from: .now)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    static func used(_ tier: Tier) -> Int { UserDefaults.standard.integer(forKey: "gemini.used.\(tier.rawValue).\(dayKey)") }
    static func exhausted(_ tier: Tier) -> Bool {
        (UserDefaults.standard.object(forKey: "gemini.cooldown.\(tier.rawValue)") as? Date ?? .distantPast) > .now
    }

    static func record(_ choice: Choice) {
        guard let tier = choice.tier else { return }
        let k = "gemini.used.\(tier.rawValue).\(dayKey)"
        UserDefaults.standard.set(used(tier) + 1, forKey: k)
    }

    static func markExhausted(_ choice: Choice) {
        guard let tier = choice.tier else { return }
        UserDefaults.standard.set(Date.now.addingTimeInterval(60), forKey: "gemini.cooldown.\(tier.rawValue)")
    }

    /// « Aujourd'hui : Flash 7/~20 · Flash-Lite 43/~500 »
    static var usageSummary: String {
        "Aujourd'hui : Flash \(used(.flash))/~\(Tier.flash.dailyBudget) · Flash-Lite \(used(.lite))/~\(Tier.lite.dailyBudget)"
    }
}
