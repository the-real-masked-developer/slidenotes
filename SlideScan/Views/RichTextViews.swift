import SwiftUI
import UIKit

/// Texte d'une page clavier, affiché (et exporté en PDF) en vectoriel, paragraphe par paragraphe.
struct RichTextStaticView: View {
    let text: NSAttributedString
    let width: CGFloat

    private struct Paragraph {
        var text: AttributedString
        var style: RichStyle
    }

    private var paragraphs: [Paragraph] {
        var result: [Paragraph] = []
        let ns = text.string as NSString
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, r, _, _ in
            var a = AttributedString()
            var first: RichStyle?
            if r.length == 0 {
                let s = r.location < text.length ? RichStyle.of(text.attributes(at: r.location, effectiveRange: nil)) : RichStyle()
                var piece = AttributedString(" ")
                piece.swiftUI.font = Font(s.uiFont as CTFont)
                result.append(Paragraph(text: piece, style: s))
                return
            }
            text.enumerateAttributes(in: r) { attrs, rr, _ in
                let s = RichStyle.of(attrs)
                if first == nil { first = s }
                var piece = AttributedString(ns.substring(with: rr))
                piece.swiftUI.font = Font(s.uiFont as CTFont)
                piece.swiftUI.foregroundColor = Color(hex: s.colorHex)
                if s.underline { piece.swiftUI.underlineStyle = .single }
                if s.strike { piece.swiftUI.strikethroughStyle = .single }
                a += piece
            }
            result.append(Paragraph(text: a, style: first ?? RichStyle()))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in
                let align: TextAlignment = p.style.align == .center ? .center : (p.style.align == .right ? .trailing : .leading)
                let frameAlign: Alignment = p.style.align == .center ? .center : (p.style.align == .right ? .trailing : .leading)
                Text(p.text)
                    .lineSpacing(max(0, (p.style.lineMultiple - 1) * p.style.size))
                    .multilineTextAlignment(align)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: frameAlign)
                    .padding(.horizontal, p.style.indent)
                    .padding(.bottom, p.style.size * 0.45)
            }
        }
        .frame(width: width, alignment: .topLeading)
        .environment(\.colorScheme, .light)
    }
}

/// Zone d'écriture au clavier d'une page (UITextView, TextKit 1 pour la coupure de page).
struct RichTextEditor: UIViewRepresentable {
    let model: NotebookEditorModel
    let pageID: UUID

    func makeCoordinator() -> Coordinator { Coordinator(model: model, pageID: pageID) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = true
        tv.textContainer.lineBreakMode = .byWordWrapping
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.overrideUserInterfaceStyle = .light
        tv.autocorrectionType = .default
        tv.attributedText = model.richText(pageID)
        tv.typingAttributes = model.typingStyle.attributes
        tv.delegate = context.coordinator
        context.coordinator.version = model.richVersion
        return tv
    }

    /// La zone garde exactement la taille de la page (moins les marges) : le texte revient à la ligne au bord,
    /// et ce qui dépasse en bas passe à la page suivante.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 600)
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        let c = context.coordinator
        if c.version != model.richVersion {
            c.version = model.richVersion
            let t = model.richText(pageID)
            if !tv.isFirstResponder, !tv.attributedText.isEqual(to: t) { tv.attributedText = t }
        }
        if let f = model.richFocus, f.page == pageID, f.token != c.focusToken {
            c.focusToken = f.token
            let t = model.richText(pageID)
            if !tv.attributedText.isEqual(to: t) { tv.attributedText = t }
            DispatchQueue.main.async {
                tv.becomeFirstResponder()
                tv.selectedRange = NSRange(location: min(f.location, tv.attributedText.length), length: 0)
                tv.typingAttributes = model.typingStyle.attributes
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let model: NotebookEditorModel
        let pageID: UUID
        var version = 0
        var focusToken = -1

        init(model: NotebookEditorModel, pageID: UUID) {
            self.model = model
            self.pageID = pageID
        }

        func textViewDidBeginEditing(_ tv: UITextView) {
            model.activeTextView = tv
            model.activeRichPage = pageID
            syncStyle(tv)
        }

        func textViewDidEndEditing(_ tv: UITextView) {
            if model.activeRichPage == pageID { model.activeRichPage = nil }
        }

        func textViewDidChange(_ tv: UITextView) {
            let sel = tv.selectedRange
            let full = tv.attributedText ?? NSAttributedString()
            let kept = model.richTextChanged(pageID, full, cursor: sel.location)
            if kept.length != full.length || !kept.isEqual(to: full) {
                tv.attributedText = kept
                if sel.location <= kept.length { tv.selectedRange = sel }
                tv.typingAttributes = model.typingStyle.attributes
            }
        }

        func textViewDidChangeSelection(_ tv: UITextView) { syncStyle(tv) }

        /// La barre clavier affiche le style là où se trouve le curseur.
        private func syncStyle(_ tv: UITextView) {
            let loc = tv.selectedRange.location
            let attrs: [NSAttributedString.Key: Any] = tv.attributedText.length > 0 && loc > 0
                ? tv.attributedText.attributes(at: min(loc - 1, tv.attributedText.length - 1), effectiveRange: nil)
                : tv.typingAttributes
            let s = RichStyle.of(attrs)
            if s != model.typingStyle { model.typingStyle = s }
            tv.typingAttributes = s.attributes
        }
    }
}

/// Barre d'outils clavier (barre flottante, sur une page « écriture clavier »).
struct RichTextToolbar: View {
    @Bindable var model: NotebookEditorModel
    @State private var showColors = false
    @State private var showStyles = false
    @State private var showFonts = false

    private var s: RichStyle { model.typingStyle }
    private static let spacings: [(CGFloat, String)] = [(1.0, "Simple"), (1.2, "1,2 (par défaut)"), (1.5, "1,5"), (2.0, "Double")]
    private static let margins: [(CGFloat, String)] = [(0, "Normales"), (28, "Moyennes"), (56, "Larges")]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                // Styles de paragraphe, comme dans un traitement de texte.
                Button { showStyles = true } label: {
                    HStack(spacing: 4) {
                        Text(ParagraphKind.detect(s).label).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(Theme.lavender, in: RoundedRectangle(cornerRadius: 9))
                }
                .help("Styles")
                .popover(isPresented: $showStyles) {
                    ParagraphStylePanel(model: model) { showStyles = false }
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }
                Button { showFonts = true } label: {
                    HStack(spacing: 4) {
                        Text(NoteFonts.label(s.font)).font(NoteFonts.font(s.font, size: 14)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(Theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                }
                .help("Police")
                .popover(isPresented: $showFonts) {
                    FontPanel(selected: s.font) { id in model.applyRichStyle { $0.font = id }; showFonts = false }
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }

                Button { model.applyRichStyle { $0.size = max(8, $0.size - 1) } } label: { icon("minus") }
                Text("\(Int(s.size))").font(.subheadline.monospacedDigit().weight(.semibold)).frame(minWidth: 24)
                Button { model.applyRichStyle { $0.size = min(48, $0.size + 1) } } label: { icon("plus") }
                divider
                toggle("bold", on: s.bold, label: "Gras") { model.applyRichStyle { $0.bold.toggle() } }
                toggle("italic", on: s.italic, label: "Italique") { model.applyRichStyle { $0.italic.toggle() } }
                toggle("underline", on: s.underline, label: "Souligné") { model.applyRichStyle { $0.underline.toggle() } }
                toggle("strikethrough", on: s.strike, label: "Barré") { model.applyRichStyle { $0.strike.toggle() } }
                Button { showColors = true } label: {
                    Circle().fill(Color(hex: s.colorHex)).frame(width: 20, height: 20)
                        .overlay(Circle().stroke(Color.gray.opacity(0.4), lineWidth: 0.5))
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Couleur du texte")
                .popover(isPresented: $showColors) {
                    ColorPaletteView(hex: Binding(get: { model.typingStyle.colorHex },
                                                  set: { h in model.applyRichStyle { $0.colorHex = h } }))
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }
                divider
                Menu {
                    ForEach(RichStyle.Align.allCases, id: \.self) { a in
                        Button(a.label, systemImage: a.icon) { model.applyRichStyle(paragraph: true) { $0.align = a } }
                    }
                } label: { icon(s.align.icon) }
                .accessibilityLabel("Alignement")
                Menu {
                    ForEach(Self.spacings, id: \.0) { item in
                        Button { model.applyRichStyle(paragraph: true) { $0.lineMultiple = item.0 } } label: {
                            if abs(s.lineMultiple - item.0) < 0.01 { Label(item.1, systemImage: "checkmark") } else { Text(item.1) }
                        }
                    }
                } label: { icon("arrow.up.and.down.text.horizontal") }
                .accessibilityLabel("Interligne")
                .help("Interligne")
                Menu {
                    ForEach(Self.margins, id: \.0) { item in
                        Button { model.applyRichStyle(paragraph: true) { $0.indent = item.0 } } label: {
                            if abs(s.indent - item.0) < 0.5 { Label(item.1, systemImage: "checkmark") } else { Text(item.1) }
                        }
                    }
                } label: { icon("rectangle.leadingthird.inset.filled") }
                .accessibilityLabel("Marges")
                .help("Marges")
                Button { model.toggleBullets() } label: { icon("list.bullet") }
                    .accessibilityLabel("Liste à puces")
                if model.textEditing {
                    divider
                    Button { model.activeTextView?.resignFirstResponder() } label: { icon("keyboard.chevron.compact.down") }
                        .accessibilityLabel("Masquer le clavier")
                }
            }
        }
    }

    private var divider: some View { Divider().frame(height: 22).padding(.horizontal, 3) }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .semibold)).frame(width: 32, height: 32)
    }

    private func toggle(_ name: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? Color.indigo : Color.primary)
                .frame(width: 32, height: 32)
                .background(on ? Color.indigo.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityLabel(label)
    }
}

/// Texte reconnu d'une diapo, modifié directement sur la page : curseur là où on a touché, clavier à l'écran
/// s'il n'y a pas de clavier physique. Aucune fenêtre intermédiaire.
struct InlineCaptionEditor: UIViewRepresentable {
    let model: NotebookEditorModel
    let photoID: UUID
    let tapPoint: CGPoint          // coordonnées de la zone de texte
    let fontSize: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(model: model, photoID: photoID) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.backgroundColor = UIColor(white: 1, alpha: 0.96)
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.overrideUserInterfaceStyle = .light
        tv.font = .systemFont(ofSize: fontSize)
        tv.textColor = .black
        tv.text = model.captionText(photoID)
        tv.delegate = context.coordinator
        tv.layer.cornerRadius = 3
        tv.layer.borderWidth = 1
        tv.layer.borderColor = UIColor(red: 0.33, green: 0.27, blue: 0.46, alpha: 0.6).cgColor
        // Barre au-dessus du clavier à l'écran : « OK » pour terminer.
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                     UIBarButtonItem(title: "OK", style: .done, target: tv, action: #selector(UIResponder.resignFirstResponder))]
        tv.inputAccessoryView = bar
        DispatchQueue.main.async {
            tv.becomeFirstResponder()
            // Le curseur se place là où le doigt a touché.
            if let pos = tv.closestPosition(to: tapPoint) {
                tv.selectedRange = NSRange(location: tv.offset(from: tv.beginningOfDocument, to: pos), length: 0)
            }
        }
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: UITextView, context: Context) -> CGSize? {
        let w = proposal.width ?? 300
        let fit = tv.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
        return CGSize(width: w, height: max(fit.height, fontSize * 1.4))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let model: NotebookEditorModel
        let photoID: UUID
        init(model: NotebookEditorModel, photoID: UUID) { self.model = model; self.photoID = photoID }

        func textViewDidChange(_ tv: UITextView) {
            model.setCaption(photoID, tv.text)
            tv.invalidateIntrinsicContentSize()
        }

        func textViewDidEndEditing(_ tv: UITextView) {
            if model.captionEdit?.photo == photoID { model.endCaptionEdit() }
        }
    }
}

// MARK: - Styles de paragraphe et polices

/// Styles de paragraphe prêts à l'emploi (comme les « styles » d'un traitement de texte).
enum ParagraphKind: String, CaseIterable, Identifiable {
    case title, subtitle, heading1, heading2, body, quote, caption
    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: return "Titre"
        case .subtitle: return "Sous-titre"
        case .heading1: return "Titre 1"
        case .heading2: return "Titre 2"
        case .body: return "Normal"
        case .quote: return "Citation"
        case .caption: return "Légende"
        }
    }

    private var base: CGFloat { max(RichText.defaultStyle.size, 8) }

    /// Taille, graisse, couleur et retrait du style (la police choisie est conservée).
    func apply(_ s: inout RichStyle) {
        s.italic = false; s.underline = false; s.strike = false; s.indent = 0; s.bullet = false
        switch self {
        case .title:    s.size = (base * 2).rounded(); s.bold = true; s.colorHex = "#1E2430"; s.lineMultiple = 1.05
        case .subtitle: s.size = (base * 1.35).rounded(); s.bold = false; s.colorHex = "#5B6472"; s.lineMultiple = 1.1
        case .heading1: s.size = (base * 1.45).rounded(); s.bold = true; s.colorHex = "#2E5BBA"; s.lineMultiple = 1.1
        case .heading2: s.size = (base * 1.15).rounded(); s.bold = true; s.colorHex = "#1E2430"; s.lineMultiple = 1.15
        case .body:     s.size = base; s.bold = false; s.colorHex = "#1E2430"; s.lineMultiple = 1.2
        case .quote:    s.size = base; s.bold = false; s.italic = true; s.colorHex = "#5B6472"; s.indent = 28; s.lineMultiple = 1.2
        case .caption:  s.size = (base * 0.8).rounded(); s.bold = false; s.colorHex = "#5B6472"; s.lineMultiple = 1.15
        }
    }

    /// Style reconnu à l'endroit du curseur.
    static func detect(_ s: RichStyle) -> ParagraphKind {
        for k in allCases {
            var t = s
            k.apply(&t)
            if abs(t.size - s.size) < 0.5, t.bold == s.bold, t.italic == s.italic, t.colorHex == s.colorHex, abs(t.indent - s.indent) < 0.5 {
                return k
            }
        }
        return .body
    }
}

/// Liste des styles, chacun affiché avec son vrai rendu.
struct ParagraphStylePanel: View {
    let model: NotebookEditorModel
    let onDone: () -> Void

    var body: some View {
        let current = ParagraphKind.detect(model.typingStyle)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Styles").font(.headline).padding(.bottom, 4)
                ForEach(ParagraphKind.allCases) { k in
                    let preview = styled(k)
                    Button {
                        model.applyRichStyle(paragraph: true) { k.apply(&$0) }
                        onDone()
                    } label: {
                        HStack {
                            Text(k.label)
                                .font(NoteFonts.font(preview.font, size: min(preview.size, 26), bold: preview.bold))
                                .italic(preview.italic)
                                .foregroundStyle(Color(hex: preview.colorHex))
                                .lineLimit(1)
                                .padding(.leading, preview.indent / 2)
                            Spacer()
                            if k == current { Image(systemName: "checkmark").foregroundStyle(Theme.ink) }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(k == current ? Theme.lavender.opacity(0.6) : Theme.card,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
                Text("Le style s'applique au paragraphe où se trouve le curseur.")
                    .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6)).padding(.top, 4)
            }
            .padding(16)
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 300)
        .frame(maxHeight: 520)
    }

    private func styled(_ k: ParagraphKind) -> RichStyle {
        var s = model.typingStyle
        k.apply(&s)
        return s
    }
}

/// Choix de la police, chaque police affichée dans son propre dessin.
struct FontPanel: View {
    let selected: String
    let onPick: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Police").font(.headline).padding(.bottom, 4)
                ForEach(NoteFonts.all) { f in
                    Button { onPick(f.id) } label: {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.label).font(NoteFonts.font(f.id, size: 19))
                                Text("La cellule est l'unité du vivant — 0123").font(NoteFonts.font(f.id, size: 13))
                                    .foregroundStyle(Theme.ink.opacity(0.7))
                                Text(f.detail).font(.caption2).foregroundStyle(Theme.ink.opacity(0.5))
                            }
                            Spacer()
                            if f.id == selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)) }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(f.id == selected ? Theme.lavender.opacity(0.6) : Theme.card,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(16)
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 320)
        .frame(maxHeight: 560)
    }
}
