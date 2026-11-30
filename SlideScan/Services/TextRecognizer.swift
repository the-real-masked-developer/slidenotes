import Vision
import CoreGraphics

enum TextRecognizer {
    static func recognize(_ cg: CGImage) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.recognitionLanguages = ["fr-FR", "en-US"]
                let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
                try? handler.perform([req])
                cont.resume(returning: layout(req.results ?? []))
            }
        }
    }

    /// Reconstruit lignes et paragraphes à partir des blocs détectés.
    static func layout(_ observations: [VNRecognizedTextObservation]) -> String {
        struct Item { let text: String; let top: CGFloat; let bottom: CGFloat; let left: CGFloat }
        let items: [Item] = observations.compactMap { o in
            guard let c = o.topCandidates(1).first else { return nil }
            let t = c.string.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            let b = o.boundingBox
            return Item(text: t, top: 1 - b.maxY, bottom: 1 - b.minY, left: b.minX)
        }.sorted { $0.top < $1.top }

        var lines: [[Item]] = []
        for item in items {
            if let last = lines.last {
                let lTop = last.map(\.top).min()!, lBottom = last.map(\.bottom).max()!
                let overlap = min(lBottom, item.bottom) - max(lTop, item.top)
                let h = min(lBottom - lTop, item.bottom - item.top)
                if overlap > 0.5 * h {
                    lines[lines.count - 1].append(item)
                    continue
                }
            }
            lines.append([item])
        }
        guard !lines.isEmpty else { return "" }

        let heights = lines.map { l in l.map(\.bottom).max()! - l.map(\.top).min()! }.sorted()
        let median = heights[heights.count / 2]

        var result = ""
        var prevBottom: CGFloat?
        for line in lines {
            let text = line.sorted { $0.left < $1.left }.map(\.text).joined(separator: " ")
            let top = line.map(\.top).min()!
            if let pb = prevBottom { result += (top - pb) > median * 0.9 ? "\n\n" : "\n" }
            result += text
            prevBottom = line.map(\.bottom).max()!
        }
        return result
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
