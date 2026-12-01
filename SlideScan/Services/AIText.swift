import UIKit

/// Appel IA générique (texte complet, sans streaming) selon le mode choisi : GitHub Models, compte ChatGPT ou API.
enum AIText {
    struct Result {
        let text: String
        let cost: Double?
        var modelNote: String? = nil     // « Gemini Flash-Lite · diapo textuelle »
    }

    /// Avec Gemini : choix automatique Flash / Flash-Lite selon `job`, et nouvel essai avec l'autre
    /// (puis GitHub Models si un jeton est enregistré) quand le quota gratuit est épuisé.
    @MainActor
    static func complete(system: String, prompt: String, image: UIImage? = nil, job: GeminiRouter.Job?) async throws -> Result {
        guard AIProvider.current == .gemini, let job else { return try await complete(system: system, prompt: prompt, image: image) }
        var choice = GeminiRouter.choose(job)
        for attempt in 0..<2 {
            guard let client = OpenAIClient.gemini(choice) else { break }
            do {
                let text = try await collect(client, system: system, prompt: prompt, image: image)
                GeminiRouter.record(choice)
                return Result(text: text, cost: nil, modelNote: choice.note)
            } catch OpenAIClient.APIError.freeLimit {
                GeminiRouter.markExhausted(choice)
                guard attempt == 0, let alt = GeminiRouter.alternative(to: choice) else { break }
                choice = alt
            }
        }
        // Dernier recours gratuit : GitHub Models.
        if GeminiRouter.allowsGitHubFallback, let gh = OpenAIClient.githubModels() {
            let text = try await collect(gh, system: system, prompt: prompt, image: image)
            return Result(text: text, cost: nil, modelNote: "GitHub Models · limite Gemini rencontrée")
        }
        throw OpenAIClient.APIError.freeLimit("Gemini")
    }

    private static func collect(_ client: OpenAIClient, system: String, prompt: String, image: UIImage?) async throws -> String {
        var text = ""
        for try await event in client.streamChat(system: system, prompt: prompt, image: image) {
            if case .text(let t) = event { text += t }
        }
        return text
    }

    @MainActor
    static func complete(system: String, prompt: String, image: UIImage? = nil) async throws -> Result {
        let provider = AIProvider.current
        switch provider {
        case .shortcut:
            let answer = try await ShortcutBridge.shared.ask(prompt: system + "\n\n" + prompt, image: image)
            return Result(text: answer, cost: nil)
        case .github, .gemini, .api:
            guard let client = OpenAIClient.forTextProvider(provider) else {
                let what = provider == .github ? "ton jeton GitHub" : provider == .gemini ? "ta clé Gemini" : "ta clé API"
                throw NSError(domain: "SlideScan", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ajoute \(what) dans Réglages."])
            }
            if provider == .api, CostTracker.overBudget {
                throw NSError(domain: "SlideScan", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "Plafond mensuel atteint (\(Pricing.format(CostTracker.monthTotal))). Modifiable dans Réglages."])
            }
            var text = ""
            var cost: Double?
            for try await event in client.streamChat(system: system, prompt: prompt, image: image) {
                switch event {
                case .text(let t): text += t
                case .usage(let i, let o):
                    if !client.isFree {
                        let c = Pricing.chatCost(input: i, output: o)
                        CostTracker.add(c)
                        cost = c
                    }
                }
            }
            return Result(text: text, cost: cost)
        }
    }
}

enum FlashcardGenerator {
    static let system = """
    Tu crées des flashcards de révision pour un étudiant, en français, à partir de ses notes de cours. \
    Questions précises et sans ambiguïté, réponses exactes et concises (1 à 3 phrases). \
    Couvre les notions importantes : définitions, mécanismes, formules, dates, exemples, pièges classiques. \
    N'invente rien qui ne découle pas du contenu fourni. \
    Réponds UNIQUEMENT avec un tableau JSON, sans texte autour : [{"q": "question", "a": "réponse"}]
    """

    static func prompt(content: String, count: Int, instructions: String) -> String {
        var p = "Génère exactement \(count) flashcards à partir de ce contenu de cours :\n\"\"\"\n\(content)\n\"\"\"\n"
        let extra = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { p += "\nConsignes supplémentaires de l'étudiant : \(extra)\n" }
        return p
    }

    /// Estimation du coût en mode API.
    static func estimatedCost(contentLength: Int, count: Int) -> Double {
        Pricing.chatCost(input: contentLength / 3 + 400, output: count * 90 + 600)
    }

    /// Lit le tableau JSON (tolère du texte autour ou des clés « question/answer »).
    static func parse(_ text: String) -> [Flashcard] {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array.compactMap { item in
            let q = (item["q"] ?? item["question"]) as? String
            let a = (item["a"] ?? item["answer"] ?? item["reponse"] ?? item["réponse"]) as? String
            guard let q = q?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let a = a?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !q.isEmpty, !a.isEmpty else { return nil }
            return Flashcard(question: q.trimmingCharacters(in: .whitespacesAndNewlines),
                             answer: a.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Texte des pages choisies (diapos, zones de texte, blocs IA).
    static func content(of doc: ScanDocument, pages: [UUID], limit: Int) -> String {
        var parts: [String] = []
        for (n, slide) in doc.slides.enumerated() where pages.contains(slide.id) && !slide.isCover {
            let texts = slide.allText + slide.photos.flatMap { photo in
                photo.notes.map(\.details) + (photo.diagram?.nodes.map(\.label) ?? [])
            }
            let joined = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
            if !joined.isEmpty { parts.append("— Page \(n + 1) —\n" + joined) }
        }
        let all = parts.joined(separator: "\n\n")
        return all.count > limit ? String(all.prefix(limit)) : all
    }

    /// Le plafond s'applique à une requête, non au carnet. Aucun caractère n'est supprimé.
    static func chunks(_ text: String, limit: Int) -> [String] {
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
