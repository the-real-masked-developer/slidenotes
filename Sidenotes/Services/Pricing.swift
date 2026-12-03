import Foundation

/// Tarifs OpenAI (en dollars par million de tokens) — modifiables dans Réglages.
/// Valeurs par défaut : grille publique d'OpenAI (texte : base gpt-5 ; images : gpt-image-2.6), à vérifier sur openai.com/api/pricing.
enum Pricing {
    struct Rate {
        let key: String
        let label: String
        let defaultValue: Double
        var value: Double {
            let v = UserDefaults.standard.double(forKey: key)
            return v > 0 ? v : defaultValue
        }
    }

    static let chatInput = Rate(key: "price_chat_in", label: "Texte : entrée", defaultValue: 1.25)
    static let chatOutput = Rate(key: "price_chat_out", label: "Texte : sortie", defaultValue: 10)
    static let imageTextInput = Rate(key: "price_img_text_in", label: "Image : consigne", defaultValue: 5)
    static let imageImageInput = Rate(key: "price_img_image_in", label: "Image : photo envoyée", defaultValue: 8)
    static let imageOutput = Rate(key: "price_img_out", label: "Image : image créée", defaultValue: 30)
    static let all = [chatInput, chatOutput, imageTextInput, imageImageInput, imageOutput]

    static let eurRateKey = "eur_rate"
    static var eurRate: Double {
        let v = UserDefaults.standard.double(forKey: eurRateKey)
        return v > 0 ? v : 0.86
    }

    static func chatCost(input: Int, output: Int) -> Double {
        Double(input) * chatInput.value / 1_000_000 + Double(output) * chatOutput.value / 1_000_000
    }

    static func imageCost(textIn: Int, imageIn: Int, output: Int) -> Double {
        (Double(textIn) * imageTextInput.value + Double(imageIn) * imageImageInput.value
         + Double(output) * imageOutput.value) / 1_000_000
    }

    // Estimations (photo ~1100 tokens + consigne ~900 ; réponse ~1500 tokens, raisonnement compris).
    static var estimateText: Double { chatCost(input: 2_000, output: 1_500) }
    static var estimateQuestionNoPhoto: Double { chatCost(input: 900, output: 1_200) }
    // Image 1536×1024 qualité moyenne ≈ 1 568 tokens de sortie.
    static var estimateImage: Double { imageCost(textIn: 250, imageIn: 0, output: 1_568) }
    static var estimateRedraw: Double { imageCost(textIn: 150, imageIn: 1_500, output: 1_568) }

    /// « 0,012 $ (≈ 0,01 €) »
    static func format(_ usd: Double) -> String {
        let digits = usd < 0.1 ? 3 : 2
        let d = usd.formatted(.number.precision(.fractionLength(digits)))
        let e = (usd * eurRate).formatted(.number.precision(.fractionLength(digits)))
        return "\(d) $ (≈ \(e) €)"
    }

    static func short(_ usd: Double) -> String {
        "≈ " + (usd * eurRate).formatted(.number.precision(.fractionLength(usd < 0.1 ? 3 : 2))) + " €"
    }
}

/// Suivi des dépenses API du mois en cours + plafond optionnel.
enum CostTracker {
    static let budgetKey = "monthly_budget_usd"

    private static var monthKey: String {
        let c = Calendar.current.dateComponents([.year, .month], from: .now)
        return "spent_\(c.year ?? 0)_\(c.month ?? 0)"
    }

    static var monthTotal: Double { UserDefaults.standard.double(forKey: monthKey) }
    static var monthCount: Int { UserDefaults.standard.integer(forKey: monthKey + "_n") }
    static var budget: Double { UserDefaults.standard.double(forKey: budgetKey) }   // 0 = pas de plafond
    static var overBudget: Bool { budget > 0 && monthTotal >= budget }

    static func add(_ usd: Double) {
        let d = UserDefaults.standard
        d.set(monthTotal + usd, forKey: monthKey)
        d.set(monthCount + 1, forKey: monthKey + "_n")
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: monthKey)
        UserDefaults.standard.removeObject(forKey: monthKey + "_n")
    }
}
