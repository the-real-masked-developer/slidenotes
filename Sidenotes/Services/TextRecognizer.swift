import Vision
import CoreGraphics

enum TextRecognizer {
    static func recognize(_ cg: CGImage) async -> String {
        (try? await recognizeChecked(cg)) ?? ""
    }

    static func recognizeChecked(_ cg: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.recognitionLanguages = ["fr-FR", "en-US"]
                let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
                do {
                    try handler.perform([req])
                    cont.resume(returning: layout(req.results ?? []))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    /// Reconstruit lignes et paragraphes à partir des blocs détectés.
    /// Une ligne reconnue (coordonnées normalisées, origine en haut à gauche).
    struct Item {
        let text: String
        let top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat
        var height: CGFloat { bottom - top }
    }

    static func layout(_ observations: [VNRecognizedTextObservation]) -> String {
        let items: [Item] = observations.compactMap { o in
            guard let c = o.topCandidates(1).first else { return nil }
            let t = c.string.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            let b = o.boundingBox
            return Item(text: t, top: 1 - b.maxY, bottom: 1 - b.minY, left: b.minX, right: b.maxX)
        }
        return layout(items: items)
    }

    /// Titre de la section qui regroupe le texte du schéma et les petites mentions (affichée en gris).
    static let diagramMarker = "Texte du schéma :"

    /// Reconstitue le texte d'une diapo SANS RIEN PERDRE :
    /// 1. titre (grand texte en haut) d'abord ;
    /// 2. colonnes de texte repérées par leurs lignes alignées à gauche, lues de gauche à droite ;
    /// 3. lignes coupées par la largeur recollées ;
    /// 4. tout le reste (étiquettes et légendes du schéma, petites mentions) conservé à la fin,
    ///    dans l'ordre de lecture, sous « Texte du schéma : » ; numéro de diapo en dernier.
    static func layout(items raw: [Item]) -> String {
        guard !raw.isEmpty else { return "" }
        let sortedHeights = raw.map(\.height).sorted()
        let median = sortedHeights[sortedHeights.count / 2]

        // Mis de côté (jamais supprimés) : numéro de diapo, texte minuscule (légendes, étiquettes d'images).
        let pageNumbers = raw.filter { $0.text.count <= 3 && $0.text.allSatisfy(\.isNumber) && $0.top > 0.85 }
        var aside = raw.filter { it in !pageNumbers.contains { $0.top == it.top && $0.left == it.left } && it.height < median * 0.55 }
        var items = raw.filter { it in
            !pageNumbers.contains { $0.top == it.top && $0.left == it.left }
                && !aside.contains { $0.top == it.top && $0.left == it.left }
        }

        // Titre : nettement plus grand que le texte courant, dans le haut de la diapo.
        let title = items.filter { $0.top < 0.3 && $0.height >= median * 1.45 }.sorted { $0.top < $1.top }
        items.removeAll { t in title.contains { $0.top == t.top && $0.left == t.left } }

        // Colonnes : abscisses de départ partagées par au moins 3 lignes.
        let bin: CGFloat = 0.015
        var anchors: [CGFloat] = []
        for it in items.sorted(by: { $0.left < $1.left }) {
            let near = items.filter { abs($0.left - it.left) < bin }
            if near.count >= 3, !anchors.contains(where: { abs($0 - it.left) < bin * 2 }) {
                anchors.append(near.map(\.left).reduce(0, +) / CGFloat(near.count))
            }
        }
        anchors.sort()

        var columns: [[Item]] = Array(repeating: [], count: anchors.count)
        var leftovers: [Item] = []
        for it in items {
            if let k = anchors.firstIndex(where: { abs($0 - it.left) < bin * 2 }) {
                columns[k].append(it)
            } else {
                leftovers.append(it)
            }
        }

        let body: [[Item]]
        if anchors.isEmpty || leftovers.count > items.count / 2 {
            // Mise en page libre (texte centré, peu de lignes) : tout dans l'ordre de lecture.
            body = [items]
        } else {
            // Une colonne aux lignes très courtes ressemble à des étiquettes : elle rejoint « Texte du schéma ».
            let isText: ([Item]) -> Bool = { col in
                col.count >= 3 && col.map { $0.right - $0.left }.reduce(0, +) / CGFloat(col.count) > 0.12
            }
            body = columns.filter(isText)
            aside += leftovers + columns.filter { !isText($0) }.flatMap { $0 }
        }

        var parts: [String] = []
        if !title.isEmpty { parts.append(lines(of: title).joined(separator: " ")) }
        for col in body where !col.isEmpty {
            parts.append(mergeContinuations(lines(of: col)).joined(separator: "\n"))
        }
        if !aside.isEmpty {
            parts.append(diagramMarker + "\n" + lines(of: aside).joined(separator: "\n"))
        }
        if !pageNumbers.isEmpty {
            parts.append("Diapo " + pageNumbers.map(\.text).joined(separator: " "))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Regroupe les éléments d'une même hauteur en lignes, de haut en bas.
    private static func lines(of items: [Item]) -> [String] {
        var lines: [[Item]] = []
        for item in items.sorted(by: { $0.top < $1.top }) {
            if let last = lines.last {
                let lTop = last.map(\.top).min()!, lBottom = last.map(\.bottom).max()!
                let overlap = min(lBottom, item.bottom) - max(lTop, item.top)
                if overlap > 0.5 * min(lBottom - lTop, item.height) {
                    lines[lines.count - 1].append(item)
                    continue
                }
            }
            lines.append([item])
        }
        return lines.map { $0.sorted { $0.left < $1.left }.map(\.text).joined(separator: " ") }
    }

    /// Recolle les lignes coupées par la largeur de la diapo :
    /// une ligne qui commence par une minuscule (ou une parenthèse) prolonge la précédente.
    static func mergeContinuations(_ lines: [String]) -> [String] {
        var out: [String] = []
        for line in lines {
            guard var prev = out.last, let first = line.first else { out.append(line); continue }
            let prevEnded = prev.hasSuffix(".") || prev.hasSuffix(":") || prev.hasSuffix("!") || prev.hasSuffix("?")
            let continues = first.isLowercase || first == "(" || first == ","
                || (prev.hasSuffix("-") && !prev.hasSuffix(" -"))
            let isBullet = "•-–—*▪●◦·→>".contains(first)
            guard continues, !isBullet, !(prevEnded && !first.isLowercase) else { out.append(line); continue }
            if prev.hasSuffix("-") && !prev.hasSuffix(" -") {
                prev += line                    // « proto- » + « oncogenes » → « proto-oncogenes »
            } else {
                prev += " " + line
            }
            out[out.count - 1] = prev
        }
        return out
    }

    /// Fusionne les retours à la ligne d'un même paragraphe (garde les puces).
    static func mergeLines(_ s: String) -> String {
        s.components(separatedBy: "\n\n").map { paragraph in
            var out = ""
            for raw in paragraph.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                if out.isEmpty { out = line; continue }
                let isBullet = line.first.map { "•-–—*▪●◦·→>".contains($0) } ?? false
                if isBullet { out += "\n" + line }
                else if out.hasSuffix("-") { out.removeLast(); out += line }
                else { out += " " + line }
            }
            return out
        }.joined(separator: "\n\n")
    }
}
