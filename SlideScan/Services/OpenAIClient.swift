import UIKit

/// Client minimal de l'API OpenAI (ChatGPT) : texte en streaming + génération / retouche d'images.
struct OpenAIClient {
    let apiKey: String
    let chatModel: String
    let imageModel: String
    var baseURL = "https://api.openai.com/v1/"
    var isFree = false
    var providerName = "GitHub Models"
    var chatFallbacks: [String] = []
    var imageFallbacks: [String] = []
    var chatModelKey: String?               // réglage où retenir le modèle qui fonctionne
    var imageModelKey: String?

    /// GitHub Models : même API que OpenAI, gratuite avec des limites quotidiennes. Texte uniquement.
    static func githubModels() -> OpenAIClient? {
        guard let token = Keychain.get(SettingsKeys.githubToken), !token.isEmpty else { return nil }
        let m = UserDefaults.standard.string(forKey: SettingsKeys.githubModel)?.trimmingCharacters(in: .whitespaces) ?? ""
        return OpenAIClient(apiKey: token, chatModel: m.isEmpty ? SettingsKeys.defaultGithubModel : m, imageModel: "",
                            baseURL: "https://models.github.ai/inference/", isFree: true, providerName: "GitHub Models",
                            chatFallbacks: SettingsKeys.githubFallbacks, chatModelKey: SettingsKeys.githubModel)
    }

    /// Google Gemini via son API compatible OpenAI. Quota gratuit avec une clé Google AI Studio.
    static func gemini() -> OpenAIClient? {
        guard let key = Keychain.get(SettingsKeys.geminiKey), !key.isEmpty else { return nil }
        let m = UserDefaults.standard.string(forKey: SettingsKeys.geminiModel)?.trimmingCharacters(in: .whitespaces) ?? ""
        return OpenAIClient(apiKey: key, chatModel: m.isEmpty ? SettingsKeys.defaultGeminiModel : m, imageModel: "",
                            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai/", isFree: true,
                            providerName: "Gemini",
                            chatFallbacks: SettingsKeys.geminiFallbacks, chatModelKey: SettingsKeys.geminiModel)
    }

    /// Gemini avec un modèle imposé par la sélection automatique (Flash / Flash-Lite).
    @MainActor
    static func gemini(_ choice: GeminiRouter.Choice) -> OpenAIClient? {
        guard var c = gemini() else { return nil }
        guard let tier = choice.tier else { return c }          // mode « modèle choisi » : réglage habituel
        c = OpenAIClient(apiKey: c.apiKey, chatModel: choice.model, imageModel: "", baseURL: c.baseURL, isFree: true,
                         providerName: "Gemini", chatFallbacks: GeminiRouter.fallbacks(for: tier), chatModelKey: nil)
        return c
    }

    /// Client texte du mode choisi (nil pour le mode Raccourcis ou si la clé manque).
    static func forTextProvider(_ provider: AIProvider) -> OpenAIClient? {
        switch provider {
        case .github: return githubModels()
        case .gemini: return gemini()
        case .api: return fromSettings()
        case .shortcut: return nil
        }
    }

    /// Client pour générer des images, selon le fournisseur choisi dans Réglages › Images.
    static func forImages() -> OpenAIClient? {
        guard SettingsKeys.imagesUseGemini else { return fromSettings() }
        guard let key = Keychain.get(SettingsKeys.geminiKey), !key.isEmpty else { return nil }
        let m = UserDefaults.standard.string(forKey: SettingsKeys.geminiImageModel)?.trimmingCharacters(in: .whitespaces) ?? ""
        return OpenAIClient(apiKey: key, chatModel: "", imageModel: m.isEmpty ? SettingsKeys.defaultGeminiImageModel : m,
                            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai/", isFree: true,
                            providerName: "Gemini", imageFallbacks: SettingsKeys.geminiImageFallbacks,
                            imageModelKey: SettingsKeys.geminiImageModel)
    }

    static func fromSettings() -> OpenAIClient? {
        guard let key = Keychain.get(SettingsKeys.apiKey), !key.isEmpty else { return nil }
        let d = UserDefaults.standard
        func value(_ k: String, _ def: String) -> String {
            let v = d.string(forKey: k)?.trimmingCharacters(in: .whitespaces) ?? ""
            return v.isEmpty ? def : v
        }
        return OpenAIClient(apiKey: key,
                            chatModel: value(SettingsKeys.chatModel, SettingsKeys.defaultChatModel),
                            imageModel: value(SettingsKeys.imageModel, SettingsKeys.defaultImageModel),
                            providerName: "OpenAI",
                            chatFallbacks: SettingsKeys.chatFallbacks, imageFallbacks: SettingsKeys.imageFallbacks,
                            chatModelKey: SettingsKeys.chatModel, imageModelKey: SettingsKeys.imageModel)
    }

    enum APIError: LocalizedError {
        case http(Int, String), noImage, freeLimit(String)
        var errorDescription: String? {
            switch self {
            case .freeLimit(let name):
                return "Limite gratuite \(name) atteinte pour le moment. Réessaie plus tard, ou passe temporairement en mode Compte ChatGPT ou API (payant) dans Réglages."
            case .http(401, _): return "Clé API invalide. Vérifie-la dans Réglages."
            case .http(429, let m): return "Quota ou limite atteinte (429). \(m)"
            case .http(let c, let m): return "Erreur du fournisseur IA \(c) : \(m)"
            case .noImage: return "Aucune image reçue."
            }
        }
    }

    private func request(_ path: String, timeout: TimeInterval = 120) -> URLRequest {
        var r = URLRequest(url: URL(string: baseURL + path)!)
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }

    static func jpegData(_ image: UIImage, maxSide: CGFloat = 1536) -> Data? {
        let s = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return resized.jpegData(compressionQuality: 0.85)
    }

    private static func message(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any], let m = err["message"] as? String { return m }
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: Texte (streaming)

    enum ChatEvent {
        case text(String)
        case usage(input: Int, output: Int)
    }

    /// Réponse en direct ; le dernier événement donne les tokens facturés (pour le coût réel).
    func streamChat(system: String, prompt: String, image: UIImage?) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var content: [[String: Any]] = [["type": "text", "text": prompt]]
                    if let image, let jpeg = Self.jpegData(image) {
                        content.append(["type": "image_url",
                                        "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())", "detail": "high"]])
                    }
                    let candidates = Self.candidates(chatModel, chatFallbacks)
                    var stream: URLSession.AsyncBytes?
                    for (n, model) in candidates.enumerated() {
                    var body: [String: Any] = [
                        "model": model,
                        "stream": true,
                        "messages": [["role": "system", "content": system], ["role": "user", "content": content]]
                    ]
                    if !isFree { body["stream_options"] = ["include_usage": true] }   // pour calculer le coût
                    var req = request("chat/completions")
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var data = Data()
                        for try await b in bytes { data.append(b) }
                        // Modèle arrêté ou inconnu : on essaie le suivant de la liste.
                        if Self.modelUnavailable(http.statusCode, data), n < candidates.count - 1 { continue }
                        if isFree && http.statusCode == 429 { throw APIError.freeLimit(providerName) }
                        if isFree && (http.statusCode == 401 || http.statusCode == 403) {
                            throw APIError.http(http.statusCode, providerName == "Gemini"
                                ? "Clé Gemini invalide. Vérifie-la dans Réglages."
                                : "Jeton GitHub invalide ou sans la permission « Models ».")
                        }
                        throw APIError.http(http.statusCode, Self.message(from: data))
                    }
                    if model != chatModel, let key = chatModelKey { UserDefaults.standard.set(model, forKey: key) }
                    stream = bytes
                    break
                    }
                    guard let bytes = stream else { throw APIError.http(404, "Aucun modèle disponible.") }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if json["error"] != nil { throw APIError.http(502, Self.message(from: data)) }
                        if let choices = json["choices"] as? [[String: Any]],
                           let reason = choices.first?["finish_reason"] as? String,
                           reason == "length" || reason == "content_filter" {
                            throw APIError.http(422, "Réponse incomplète (\(reason)). Réduis le contenu ou change de modèle.")
                        }
                        if let usage = json["usage"] as? [String: Any],
                           let input = usage["prompt_tokens"] as? Int, let output = usage["completion_tokens"] as? Int {
                            continuation.yield(.usage(input: input, output: output))
                        }
                        if let choices = json["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let text = delta["content"] as? String {
                            continuation.yield(.text(text))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Images

    struct ImageResult {
        let image: UIImage
        let cost: Double
    }

    func generateImage(prompt: String) async throws -> ImageResult {
        let (data, response) = try await withImageModel { model in
            var req = request("images/generations", timeout: 240)
            let body: [String: Any] = providerName == "Gemini"
                ? ["model": model, "prompt": prompt, "n": 1, "response_format": "b64_json"]
                : ["model": model, "prompt": prompt, "size": "1536x1024", "quality": "medium", "n": 1]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return req
        }
        return try await Self.decodeImage(data, response, fallbackCost: isFree ? 0 : Pricing.estimateImage)
    }

    /// Essaie le modèle d'image configuré puis ceux de secours ; retient celui qui marche.
    private func withImageModel(_ make: (String) throws -> URLRequest) async throws -> (Data, URLResponse) {
        let candidates = Self.candidates(imageModel, imageFallbacks)
        var last: (Data, URLResponse)?
        for (n, model) in candidates.enumerated() {
            let (data, response) = try await URLSession.shared.data(for: try make(model))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            if status != 200, Self.modelUnavailable(status, data), n < candidates.count - 1 { last = (data, response); continue }
            if status == 200, model != imageModel, let key = imageModelKey { UserDefaults.standard.set(model, forKey: key) }
            return (data, response)
        }
        if let last { return last }
        throw APIError.noImage
    }

    private static func candidates(_ preferred: String, _ fallbacks: [String]) -> [String] {
        [preferred] + fallbacks.filter { $0 != preferred }
    }

    /// Réponse typique d'un modèle arrêté / inconnu (404, ou 400 mentionnant le modèle).
    private static func modelUnavailable(_ status: Int, _ data: Data) -> Bool {
        let m = message(from: data).lowercased()
        if status == 404 { return true }
        guard status == 400 || status == 403 || status == 410 else { return false }
        return m.contains("model") && (m.contains("not found") || m.contains("does not exist") || m.contains("deprecat")
            || m.contains("not supported") || m.contains("unknown") || m.contains("no longer") || m.contains("invalid"))
    }

    /// Retouche à partir de la photo de la diapo (ex. : redessiner un schéma au propre).
    func editImage(_ image: UIImage, prompt: String) async throws -> ImageResult {
        if providerName == "Gemini" {
            throw APIError.http(400, "Redessiner un schéma n'est disponible qu'avec OpenAI (Réglages › Images).")
        }
        guard let jpeg = Self.jpegData(image) else { throw APIError.noImage }
        let (data, response) = try await withImageModel { model in
            let boundary = "SlideScan-\(UUID().uuidString)"
            var req = request("images/edits", timeout: 240)
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            func field(_ name: String, _ value: String) {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            field("model", model)
            field("prompt", prompt)
            field("size", "1536x1024")
            field("quality", "medium")
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"slide.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(jpeg)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            req.httpBody = body
            return req
        }
        return try await Self.decodeImage(data, response, fallbackCost: Pricing.estimateRedraw)
    }

    private static func decodeImage(_ data: Data, _ response: URLResponse, fallbackCost: Double) async throws -> ImageResult {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw APIError.http(http.statusCode, message(from: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first else { throw APIError.noImage }

        var cost = fallbackCost
        if let usage = json["usage"] as? [String: Any], let output = usage["output_tokens"] as? Int {
            let details = usage["input_tokens_details"] as? [String: Any]
            let textIn = details?["text_tokens"] as? Int ?? (usage["input_tokens"] as? Int ?? 0)
            let imageIn = details?["image_tokens"] as? Int ?? 0
            cost = Pricing.imageCost(textIn: textIn, imageIn: imageIn, output: output)
        }

        if let b64 = first["b64_json"] as? String, let d = Data(base64Encoded: b64), let img = UIImage(data: d) {
            return ImageResult(image: img, cost: cost)
        }
        if let s = first["url"] as? String, let url = URL(string: s) {
            let (d, _) = try await URLSession.shared.data(from: url)
            if let img = UIImage(data: d) { return ImageResult(image: img, cost: cost) }
        }
        throw APIError.noImage
    }
}

enum AIPrompts {
    static let languageKey = "notesLanguage"     // "fr" (défaut), "slide" (langue de la diapo), "en"
    static let fieldKey = "studyField"           // filière / niveau, ex. « Médecine, 3e année »

    /// Langue et niveau demandés à l'IA (réglages « Langue des notes » et « Ma filière »).
    static var audience: String {
        let d = UserDefaults.standard
        let lang: String
        switch d.string(forKey: languageKey) ?? "fr" {
        case "slide": lang = "Réponds dans la langue de la diapositive."
        case "en": lang = "Answer in English."
        default: lang = "Réponds toujours en français, même si la diapositive est dans une autre langue (garde entre parenthèses les termes techniques d'origine utiles pour l'examen)."
        }
        let field = d.string(forKey: fieldKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return lang + (field.isEmpty ? "" : " L'étudiant suit : \(field). Adapte le niveau, le vocabulaire et les exemples à cette formation.")
    }

    private static let base = """
    Tu es un assistant pédagogique pour un étudiant qui photographie les diapositives de son cours. \
    Tu reçois la photo d'une diapositive et le texte reconnu automatiquement (il peut contenir des erreurs de lecture). \
    Sois exact, clair et concis. Si une information est incertaine, dis-le explicitement.
    """

    static var system: String {
        base + " " + audience + " Écris en texte brut : pas de Markdown, pas de #, pas de **. Utilise des puces « • » pour les listes."
    }

    /// Pour les notes en marge : mots-clés en **gras** autorisés (affichés en gras sur la page).
    static var sideNotesSystem: String { base + " " + audience }

    static func title(_ kind: AIResult.Kind, question: String? = nil) -> String {
        switch kind {
        case .describe: return "Description de l'image"
        case .complements: return "Compléments d'information"
        case .substitutes: return "Explication alternative"
        case .illustrations: return "Idées d'illustrations"
        case .question: return question ?? "Question"
        case .image: return "Illustration"
        }
    }

    static func prompt(_ kind: AIResult.Kind, slideText: String, question: String?) -> String {
        let context = "Texte reconnu sur la diapositive :\n\"\"\"\n\(slideText.prefix(4000))\n\"\"\"\n\n"
        switch kind {
        case .describe:
            return context + "Décris précisément les images, schémas, graphiques et tableaux de cette diapositive : ce qu'ils représentent, leurs éléments, les relations entre eux, et ce qu'il faut en retenir. Si la diapositive ne contient que du texte, dis-le en une phrase."
        case .complements:
            return context + "Propose des compléments d'information utiles pour comprendre et réviser cette diapositive : définitions des notions clés, contexte, un ou deux exemples concrets, et les pièges ou points souvent demandés à l'examen."
        case .substitutes:
            return context + "Propose un substitut au contenu de cette diapositive pour quelqu'un qui ne l'a pas comprise : une explication plus simple, une analogie parlante, puis une version reformulée et synthétique en quelques puces."
        case .illustrations:
            return context + "Propose 3 idées d'illustrations ou de schémas qui aideraient à comprendre cette diapositive. Pour chacune, écris une ligne qui commence exactement par « Idée : » suivie d'un titre court, puis une ou deux phrases qui décrivent l'illustration."
        case .question:
            return context + (question ?? "")
        case .image:
            return ""
        }
    }

    static func illustration(idea: String, slideText: String) -> String {
        "Illustration pédagogique claire et épurée, style schéma de manuel scolaire, fond blanc, libellés courts en français sans fautes. Sujet : \(idea). Contexte du cours : \(slideText.prefix(600))"
    }

    static let redraw = "Redessine proprement le contenu visuel de cette diapositive de cours (schémas, graphiques, tableaux) : rendu net et épuré, très lisible, fond blanc, mêmes éléments, même disposition et mêmes libellés, orthographe correcte. N'ajoute aucun élément."

    /// Extrait les lignes « Idée : … » d'une réponse.
    static func ideas(in text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            let t = line.trimmingCharacters(in: CharacterSet(charactersIn: " •-–\t"))
            guard t.lowercased().hasPrefix("idée") else { return nil }
            guard let colon = t.firstIndex(of: ":") else { return nil }
            let idea = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return idea.isEmpty ? nil : idea
        }
    }
}
