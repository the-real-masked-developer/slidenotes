import UIKit

/// Mise en forme d'un passage de texte (page « écriture clavier »).
/// Enregistrée en JSON (lecture tolérante), et non en RTF : les polices système (SF, New York…) y survivent mal.
struct RichStyle: Codable, Hashable {
    enum Align: String, Codable, CaseIterable {
        case left, center, right, justified
        var ns: NSTextAlignment {
            switch self {
            case .left: return .left
            case .center: return .center
            case .right: return .right
            case .justified: return .justified
            }
        }
        var icon: String {
            switch self {
            case .left: return "text.alignleft"
            case .center: return "text.aligncenter"
            case .right: return "text.alignright"
            case .justified: return "text.justify"
            }
        }
        var label: String {
            switch self {
            case .left: return "À gauche"
            case .center: return "Centré"
            case .right: return "À droite"
            case .justified: return "Justifié"
            }
        }
    }

    var font = NoteFonts.defaultID
    var size: CGFloat = 14
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var colorHex = "#1E2430"
    var align: Align = .left
    var lineMultiple: CGFloat = 1.2       // interligne
    var indent: CGFloat = 0                // marge supplémentaire gauche et droite
    var bullet = false

    static let key = NSAttributedString.Key("sidenotes.style")

    var uiFont: UIFont { NoteFonts.uiFont(font, size: size, bold: bold, italic: italic) }

    var attributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.alignment = align.ns
        p.lineHeightMultiple = lineMultiple
        p.paragraphSpacing = size * 0.45
        p.firstLineHeadIndent = indent
        p.headIndent = indent + (bullet ? size * 1.1 : 0)
        p.tailIndent = -indent
        var a: [NSAttributedString.Key: Any] = [
            .font: uiFont, .foregroundColor: UIColor(hex: colorHex), .paragraphStyle: p, Self.key: self,
        ]
        if underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return a
    }

    /// Style d'un passage (texte collé sans style : on garde au moins la taille).
    static func of(_ attrs: [NSAttributedString.Key: Any]) -> RichStyle {
        if let s = attrs[key] as? RichStyle { return s }
        var s = RichStyle()
        if let f = attrs[.font] as? UIFont {
            s.size = f.pointSize
            s.bold = f.fontDescriptor.symbolicTraits.contains(.traitBold)
            s.italic = f.fontDescriptor.symbolicTraits.contains(.traitItalic)
            if let match = NoteFonts.all.first(where: { $0.id == f.familyName }) { s.font = match.id }
        }
        return s
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RichStyle()
        font = try c.decodeIfPresent(String.self, forKey: .font) ?? d.font
        size = try c.decodeIfPresent(CGFloat.self, forKey: .size) ?? d.size
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? false
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        underline = try c.decodeIfPresent(Bool.self, forKey: .underline) ?? false
        strike = try c.decodeIfPresent(Bool.self, forKey: .strike) ?? false
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? d.colorHex
        align = (try? c.decodeIfPresent(Align.self, forKey: .align)) ?? .left
        lineMultiple = try c.decodeIfPresent(CGFloat.self, forKey: .lineMultiple) ?? d.lineMultiple
        indent = try c.decodeIfPresent(CGFloat.self, forKey: .indent) ?? 0
        bullet = try c.decodeIfPresent(Bool.self, forKey: .bullet) ?? false
    }
}

enum RichText {
    struct Run: Codable { var text: String; var style: RichStyle }

    /// Style de départ d'une nouvelle page clavier (police choisie dans les réglages).
    static var defaultStyle: RichStyle {
        var s = RichStyle()
        if let f = UserDefaults.standard.string(forKey: "keyboard.font") { s.font = f }
        let size = UserDefaults.standard.double(forKey: "keyboard.size")
        if size > 36 { UserDefaults.standard.set(14.0, forKey: "keyboard.size") }   // réparée (ancienne erreur qui la doublait)
        else if size >= 8 { s.size = size }
        return s
    }

    /// Texte brut (recherche, flashcards, IA).
    static func plainText(_ data: Data?) -> String {
        guard let data, let runs = try? JSONDecoder().decode([Run].self, from: data) else { return "" }
        return runs.map(\.text).joined()
    }

    /// Saut de page et marque invisible qui démarre la page suivante.
    static let pageBreak = "\u{0C}"
    static let pageStart = "\u{200B}"

    static func encode(_ a: NSAttributedString) -> Data {
        var runs: [Run] = []
        a.enumerateAttributes(in: NSRange(location: 0, length: a.length)) { attrs, range, _ in
            let t = (a.string as NSString).substring(with: range)
            let s = RichStyle.of(attrs)
            if let last = runs.last, last.style == s { runs[runs.count - 1].text += t } else { runs.append(Run(text: t, style: s)) }
        }
        return (try? JSONEncoder().encode(runs)) ?? Data()
    }

    static func decode(_ data: Data?) -> NSAttributedString {
        guard let data, !data.isEmpty, let runs = try? JSONDecoder().decode([Run].self, from: data) else {
            return NSAttributedString()
        }
        let m = NSMutableAttributedString()
        for r in runs { m.append(NSAttributedString(string: r.text, attributes: r.style.attributes)) }
        return m
    }

    /// Zone d'écriture d'une page (dans les marges).
    static func pageMargin(_ value: CGFloat?) -> CGFloat {
        guard let value, value.isFinite else { return 0 }
        return max(0, min(120, value))
    }

    static func textSize(pageWidth: CGFloat, pageHeight: CGFloat, pageMargin: CGFloat = 0) -> CGSize {
        CGSize(width: max(1, pageWidth - 2 * (PageMetrics.margin + Self.pageMargin(pageMargin))),
               height: max(1, pageHeight - 2 * PageMetrics.margin))
    }

    /// Ce qui tient sur la page, et le reste (pour la page suivante). On mesure ligne par ligne sur une hauteur
    /// illimitée (comme l'affiche la zone d'écriture) : la coupure tombe toujours au début d'une ligne, et une ligne
    /// vide finale (touche Entrée) ne fait pas partir le texte sur une autre page.
    static func split(_ a: NSAttributedString, size: CGSize) -> (fit: NSAttributedString, rest: NSAttributedString) {
        guard a.length > 0 else { return (a, NSAttributedString()) }
        // Saut de page (caractère « saut de page ») : la suite part toujours sur la page suivante.
        let ns = a.string as NSString
        let br = ns.range(of: RichText.pageBreak)
        var forced: Int? = nil
        if br.location != NSNotFound, br.location + 1 < a.length { forced = br.location + 1 }
        let storage = NSTextStorage(attributedString: forced.map { a.attributedSubstring(from: NSRange(location: 0, length: $0)) } ?? a)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: size.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        // Tout tient : rien à déplacer (sauf ce qui suit un saut de page).
        if layout.usedRect(for: container).height <= size.height + 0.5 {
            guard let f = forced else { return (a, NSAttributedString()) }
            return (a.attributedSubstring(from: NSRange(location: 0, length: f)),
                    a.attributedSubstring(from: NSRange(location: f, length: a.length - f)))
        }
        var cut: Int?
        let glyphs = layout.glyphRange(for: container)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, stop in
            if rect.maxY > size.height + 0.5 {
                cut = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil).location
                stop.pointee = true
            }
        }
        guard var end = cut, end < a.length else { return (a, NSAttributedString()) }
        // TextKit peut ne faire tenir aucune ligne : avancer d'un caractère composé entier,
        // jamais d'une seule unité UTF-16 (emoji, accents combinés).
        if end == 0 { end = ns.rangeOfComposedCharacterSequence(at: 0).length }
        else if end < a.length {
            let cluster = ns.rangeOfComposedCharacterSequence(at: end)
            if cluster.location < end { end = cluster.location > 0 ? cluster.location : NSMaxRange(cluster) }
        }
        return (a.attributedSubstring(from: NSRange(location: 0, length: end)),
                a.attributedSubstring(from: NSRange(location: end, length: a.length - end)))
    }
}

extension UIColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
