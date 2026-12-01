import UIKit

/// Notes en marge générées par l'IA pour chaque photo de diapo, en UNE seule requête (économe en quota).
enum SideNotes {
    static let enabledKey = "autoSideNotes"            // notes automatiques après chaque photo (défaut : oui)
    static let kindsKey = "autoSideNotesKinds"         // types de notes choisis

    static var autoEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static var enabledKinds: [SideNote.Kind] {
        guard let raw = UserDefaults.standard.string(forKey: kindsKey) else { return SideNote.Kind.allCases }
        let kinds = raw.split(separator: ",").compactMap { SideNote.Kind(rawValue: String($0)) }
        return kinds.isEmpty ? SideNote.Kind.allCases : kinds
    }

    static func setEnabled(_ kind: SideNote.Kind, _ on: Bool) {
        var kinds = Set(enabledKinds)
        if on { kinds.insert(kind) } else { kinds.remove(kind) }
        let ordered = SideNote.Kind.allCases.filter { kinds.contains($0) }
        UserDefaults.standard.set(ordered.map(\.rawValue).joined(separator: ","), forKey: kindsKey)
    }

    static func prompt(slideText: String, kinds: [SideNote.Kind]) -> String {
        var fields: [String] = []
        for k in kinds {
            switch k {
            case .complement:
                fields.append("\"complement\": compléments d'information utiles pour comprendre et réviser (contexte, définitions des notions clés, un exemple concret), 3 à 5 puces « • »")
            case .reexplain:
                fields.append("\"reexplication\": réexplique le contenu simplement et pédagogiquement, avec une analogie si elle aide, en 3 à 5 phrases")
            case .schema:
                fields.append("\"schema\": s'il y a un schéma, un graphique ou un tableau, explique-le élément par élément et ce qu'il faut en retenir ; sinon null")
            case .correction:
                fields.append("\"correction\": si la diapositive contient un exercice ou une question, donne la correction détaillée ; sinon signale les erreurs ou imprécisions éventuelles (y compris les mots mal lus dans le texte reconnu) ; null s'il n'y a rien à corriger")
            }
        }
        return """
        Voici la photo d'une diapositive de cours et le texte reconnu automatiquement :
        \"\"\"
        \(slideText.prefix(4000))
        \"\"\"

        Rédige des notes en marge pour un étudiant. Réponds UNIQUEMENT avec un objet JSON, sans texte autour.
        Pour chaque clé ci-dessous, donne un objet {"essentiel": [...], "detail": "..."} (ou null si la note ne s'applique pas) :
        - "essentiel" : 2 à 4 puces TRÈS courtes (20 mots maximum chacune), sans symbole de puce ; mets 1 ou 2 mots-clés par puce en **gras** ;
        - "detail" : l'explication complète, claire et structurée (paragraphes courts, puces « • » si utile).
        Clés attendues :
        \(fields.map { "- " + $0 }.joined(separator: "\n"))
        Contenu exact, n'invente rien : si tu n'es pas sûr, dis-le.
        """
    }

    static func parse(_ text: String, kinds: [SideNote.Kind]) -> [SideNote] {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return kinds.compactMap { k in
            let keys: [String]
            switch k {
            case .complement: keys = ["complement", "complément", "complements"]
            case .reexplain: keys = ["reexplication", "réexplication", "explication"]
            case .schema: keys = ["schema", "schéma"]
            case .correction: keys = ["correction", "corrections"]
            }
            let value = keys.lazy.compactMap { json[$0] }.first
            var essentiel: [String] = []
            var detail = ""
            if let obj = value as? [String: Any] {
                if let a = obj["essentiel"] as? [String] { essentiel = a }
                else if let s = obj["essentiel"] as? String { essentiel = s.components(separatedBy: "\n") }
                detail = (obj["detail"] as? String) ?? (obj["détail"] as? String) ?? ""
            } else if let s = value as? String {
                // Réponse en texte simple : les premières lignes servent d'essentiel.
                let lines = s.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                essentiel = Array(lines.prefix(4))
                detail = s
            } else if let a = value as? [String] {
                essentiel = Array(a.prefix(4))
                detail = a.map { "• " + $0 }.joined(separator: "\n")
            }
            essentiel = essentiel.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "•-–* ").union(.whitespacesAndNewlines)) }
                .filter { !$0.isEmpty && $0.lowercased() != "null" }
            guard !essentiel.isEmpty else { return nil }
            return SideNote(kind: k, text: essentiel.prefix(4).joined(separator: "\n"),
                            details: detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
