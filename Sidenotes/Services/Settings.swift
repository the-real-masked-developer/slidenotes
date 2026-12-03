import Foundation
import Security

enum SettingsKeys {
    static let flashMode = "flashMode"                 // 0 = désactivé (défaut), 1 = activé, 2 = auto
    static let autoCaptureDefault = "autoCaptureDefault"
    static let enhanceDefault = "enhanceDefault"
    static let chatModel = "openaiChatModel"
    static let imageModel = "openaiImageModel"
    static let apiKey = "openai_api_key"               // stockée dans le trousseau, jamais en clair
    static let aiProvider = "aiProvider"               // "shortcut" (défaut) ou "api"
    static let shortcutName = "shortcutName"
    static let githubToken = "github_token"            // trousseau
    static let githubModel = "githubModel"
    static let defaultGithubModel = "openai/gpt-4.1"

    static var hasGithubToken: Bool { Keychain.get(githubToken) != nil }
    static let geminiKey = "gemini_api_key"            // trousseau
    static let geminiModel = "geminiModel"
    static let defaultGeminiModel = "gemini-2.5-flash"
    static var hasGeminiKey: Bool { Keychain.get(geminiKey) != nil }

    static var hasAPIKey: Bool { Keychain.get(apiKey) != nil }

    // Images : fournisseur et modèle (OpenAI ou Google Gemini)
    static let imageProvider = "imageProvider"         // "openai" (défaut) ou "gemini"
    static let geminiImageModel = "geminiImageModel"
    static let defaultGeminiImageModel = "imagen-4.0-generate-001"
    static let geminiImageFallbacks = ["imagen-4.0-generate-001", "imagen-4.0-fast-generate-001", "imagen-3.0-generate-002"]
    static var imagesUseGemini: Bool { UserDefaults.standard.string(forKey: imageProvider) == "gemini" }

    /// Peut-on générer des images avec les clés enregistrées ?
    static var canGenerateImages: Bool { imagesUseGemini ? hasGeminiKey : hasAPIKey }
    /// La retouche (schéma redessiné à partir de la photo) n'existe que chez OpenAI.
    static var canRedrawImages: Bool { !imagesUseGemini && hasAPIKey }

    static let defaultChatModel = "gpt-5.6-sol"
    static let defaultImageModel = "gpt-image-2.6-flare"

    /// Modèles de secours, essayés dans l'ordre si un modèle est arrêté par son fournisseur.
    /// Le premier qui répond est retenu automatiquement dans les réglages.
    static let chatFallbacks = ["gpt-5.6-sol", "gpt-5.5", "gpt-5.2", "gpt-5.1", "gpt-4.1"]
    static let imageFallbacks = ["gpt-image-2.6-flare", "gpt-image-2.6-sunburst", "gpt-image-2.5-flare", "gpt-image-2"]
    static let githubFallbacks = ["openai/gpt-4.1", "openai/gpt-4o", "openai/gpt-5-mini", "openai/gpt-4.1-mini"]
    static let geminiFallbacks = ["gemini-2.5-flash", "gemini-flash-latest", "gemini-3-flash", "gemini-2.0-flash"]

    static var enhanceByDefault: Bool { UserDefaults.standard.object(forKey: enhanceDefault) as? Bool ?? false }   // couleurs d'origine par défaut
    /// Afficher le texte lu sous la photo (par défaut : non ; il est quand même lu pour la recherche et l'IA).
    static let showSlideTextKey = "photo.showText"
    static var showSlideTextByDefault: Bool { UserDefaults.standard.object(forKey: showSlideTextKey) as? Bool ?? false }
    /// Garder le texte des schémas (étiquettes) dans le texte affiché (par défaut : oui ; toujours conservé en mémoire).
    static let schemaTextKey = "ocr.schemaText"
    static var schemaTextByDefault: Bool { UserDefaults.standard.object(forKey: schemaTextKey) as? Bool ?? true }
}

enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Sidenotes",
         kSecAttrAccount as String: key]
    }

    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        setData(value.isEmpty ? nil : Data(value.utf8), for: key)
    }

    @discardableResult
    static func setData(_ data: Data?, for key: String) -> Bool {
        let q = query(key) as CFDictionary
        guard let data else {
            let status = SecItemDelete(q)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        // Mettre à jour sans supprimer l'ancien secret avant d'avoir écrit le nouveau.
        let status = SecItemUpdate(q, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(key)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func data(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
