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
        tv.accessibilityIdentifier = "keyboard.editor"          // tests automatiques
        context.coordinator.version = model.richPageRevision(pageID)
        context.coordinator.reloadToken = model.richReloadToken
        return tv
    }

    /// La zone garde exactement la taille de la page (moins les marges) : le texte revient à la ligne au bord,
    /// et ce qui dépasse en bas passe à la page suivante.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 600)
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        let c = context.coordinator
        let version = model.richPageRevision(pageID)
        let forced = c.reloadToken != model.richReloadToken
        if c.version != version || forced {
            c.version = version
            let t = model.richText(pageID)
            // Annuler / rétablir : le texte est remis même pendant la frappe.
            c.reloadToken = model.richReloadToken
            if (forced || !tv.isFirstResponder), !tv.attributedText.isEqual(to: t) || forced {
                let sel = tv.selectedRange
                tv.attributedText = t
                tv.selectedRange = NSRange(location: min(sel.location, t.length), length: 0)
            }
        }
        if let f = model.richFocus(on: pageID), f.token != c.focusToken {
            c.focusToken = f.token
            let t = model.richText(pageID)
            if !tv.attributedText.isEqual(to: t) { tv.attributedText = t }
            DispatchQueue.main.async {
                guard model.tool == .text, model.richFocus?.token == f.token else { return }
                guard tv.window != nil, tv.becomeFirstResponder() else { c.focusToken = -1; return }
                tv.selectedRange = NSRange(location: min(f.location, tv.attributedText.length), length: 0)
                tv.typingAttributes = model.typingStyle.attributes
                model.richFocus = nil
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let model: NotebookEditorModel
        let pageID: UUID
        var version = ""
        var reloadToken = 0
        var focusToken = -1
        private var pending: Task<Void, Never>?
        private var hasPending = false

        init(model: NotebookEditorModel, pageID: UUID) {
            self.model = model
            self.pageID = pageID
        }

        func textViewDidBeginEditing(_ tv: UITextView) {
            model.activeTextView = tv
            model.activeRichPage = pageID
            if let explicit = model.insertionStyle {
                tv.typingAttributes = explicit.attributes
            } else if model.notebookMetadata?.typingFont != nil || model.notebookMetadata?.typingSize != nil {
                var style = RichStyle.of(tv.typingAttributes)
                let saved = model.notebookTypingStyle
                if model.notebookMetadata?.typingFont != nil { style.font = saved.font }
                if model.notebookMetadata?.typingSize != nil { style.size = saved.size }
                model.insertionStyle = style
                tv.typingAttributes = style.attributes
            }
            syncStyle(tv)
        }

        func textViewDidEndEditing(_ tv: UITextView) {
            finishPending(tv, followCursor: false)
            if model.activeRichPage == pageID {
                model.activeRichPage = nil
                model.activeTextView = nil
            }
        }

        func textView(_ tv: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if range.length == 0, !text.isEmpty, tv.markedTextRange == nil, let explicit = model.insertionStyle,
               RichStyle.of(tv.typingAttributes) != explicit {
                tv.typingAttributes = explicit.attributes
            }
            return true
        }

        func textViewDidChange(_ tv: UITextView) {
            // Le texte complet est conservé avant tout changement de page. Ne pas déplacer le
            // curseur au milieu d'un mot ni interrompre la composition du clavier.
            model.stageRichEdit(pageID, tv.attributedText ?? NSAttributedString())
            hasPending = true
            model.flushPendingRichEdit = { [weak self, weak tv] in
                if let self, let tv { self.finishPending(tv, followCursor: false) }
            }
            schedulePagination(tv)
        }

        private func schedulePagination(_ tv: UITextView) {
            pending?.cancel()
            guard tv.markedTextRange == nil else { return }
            pending = Task { [weak self, weak tv] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, let tv else { return }
                self.finishPending(tv, followCursor: true)
            }
        }

        private func finishPending(_ tv: UITextView, followCursor: Bool) {
            guard hasPending else { return }
            pending?.cancel()
            pending = nil
            hasPending = false
            model.flushPendingRichEdit = nil
            let sel = tv.selectedRange
            let full = tv.attributedText ?? NSAttributedString()
            let style = tv.typingAttributes
            let kept = model.richTextChanged(pageID, full, cursor: sel.location, followCursor: followCursor && tv.isFirstResponder)
            version = model.richPageRevision(pageID)
            if !kept.isEqual(to: full) {
                tv.attributedText = kept
                let location = min(sel.location, kept.length)
                tv.selectedRange = NSRange(location: location, length: min(sel.length, kept.length - location))
                tv.typingAttributes = style
            }
        }

        func textViewDidChangeSelection(_ tv: UITextView) {
            syncStyle(tv)
            if hasPending && tv.markedTextRange == nil { schedulePagination(tv) }
        }

        /// La barre clavier affiche le style là où se trouve le curseur.
        private func syncStyle(_ tv: UITextView) {
            guard !model.applyingTypingStyle, tv.markedTextRange == nil else { return }
            let sel = tv.selectedRange
            let text = tv.attributedText ?? NSAttributedString()
            let attrs: [NSAttributedString.Key: Any]
            if sel.length == 0, let explicit = model.insertionStyle {
                // Le caractère précédent peut avoir une autre taille/police.
                attrs = explicit.attributes
            } else if sel.length > 0, sel.location < text.length {
                // Texte sélectionné : on montre son style (gras, italique, souligné… visibles sur les icônes).
                model.insertionStyle = nil
                attrs = text.attributes(at: sel.location, effectiveRange: nil)
            } else if text.length > 0, sel.location > 0 {
                attrs = text.attributes(at: min(sel.location - 1, text.length - 1), effectiveRange: nil)
            } else {
                attrs = tv.typingAttributes
            }
            let s = RichStyle.of(attrs)
            if s != model.typingStyle { model.typingStyle = s }
            // Jamais pendant une saisie en cours (suggestion, correction, accent) : la réécrire peut l'annuler
            // et effacer des lettres. Et seulement si le style change vraiment.
            if tv.markedTextRange == nil, RichStyle.of(tv.typingAttributes) != s { tv.typingAttributes = s.attributes }
        }
    }
}

/// Barre d'outils clavier (barre flottante, sur une page « écriture clavier »).
struct RichTextToolbar: View {
    @Bindable var model: NotebookEditorModel
    @State private var showColors = false
    @State private var showStyles = false
    @State private var showFonts = false
    @State private var showSpacing = false
    @State private var showMargins = false
    @State private var showSize = false
    static let sizeRange: ClosedRange<CGFloat> = 6...96

    private var s: RichStyle { model.typingStyle }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                // Styles de paragraphe, comme dans un traitement de texte.
                Button { showStyles = true } label: {
                    HStack(spacing: 4) {
                        Text(ParagraphKind.detect(s, notebook: model.notebookTypingStyle, overrideFont: model.notebookMetadata?.typingFont != nil, overrideSize: model.notebookMetadata?.typingSize != nil).label).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(Theme.lavender, in: RoundedRectangle(cornerRadius: 9))
                }
                .help("Styles")
                .accessibilityIdentifier("keyboard.styles")          // tests automatiques
                .accessibilityValue(ParagraphKind.detect(s, notebook: model.notebookTypingStyle, overrideFont: model.notebookMetadata?.typingFont != nil, overrideSize: model.notebookMetadata?.typingSize != nil).label)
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
                .accessibilityIdentifier("keyboard.font")
                .accessibilityValue(NoteFonts.label(s.font))
                .popover(isPresented: $showFonts) {
                    FontPanel(selected: s.font) { id in model.applyRichStyle(persistTypography: true) { $0.font = id }; showFonts = false }
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }

                // Taille du texte : − / + , valeur (touche = tailles prêtes + grand curseur), et curseur rapide.
                Button { model.applyRichStyle(persistTypography: true) { $0.size = max(Self.sizeRange.lowerBound, $0.size - 1) } } label: { icon("minus") }
                Button { showSize = true } label: {
                    Text("\(Int(s.size.rounded()))").font(.subheadline.monospacedDigit().weight(.semibold))
                        .frame(minWidth: 30).frame(height: 32)
                        .background(Theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityLabel("Taille du texte : \(Int(s.size)) points")
                .accessibilityIdentifier("keyboard.size")
                .accessibilityValue("\(Int(s.size))")
                .help("Taille du texte")
                .popover(isPresented: $showSize) {
                    TextSizePanel(model: model)
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }
                Button { model.applyRichStyle(persistTypography: true) { $0.size = min(Self.sizeRange.upperBound, $0.size + 1) } } label: { icon("plus") }
                Slider(value: Binding(get: { Double(model.typingStyle.size) },
                                      set: { v in model.applyRichStyle(persistTypography: true) { $0.size = CGFloat(v.rounded()) } }),
                       in: Double(Self.sizeRange.lowerBound)...Double(Self.sizeRange.upperBound))
                    .frame(width: 120)
                    .accessibilityLabel("Curseur de taille du texte")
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
                Button { showSpacing = true } label: { icon("arrow.up.and.down.text.horizontal") }
                    .accessibilityLabel("Interligne")
                    .help("Interligne")
                    .popover(isPresented: $showSpacing) {
                        ValueSliderPanel(title: "Interligne", icon: "arrow.up.and.down.text.horizontal",
                                         value: Binding(get: { Double(model.typingStyle.lineMultiple) },
                                                        set: { v in model.applyRichStyle(paragraph: true) { $0.lineMultiple = CGFloat(v) } }),
                                         range: 0.8...3, step: 0.05, format: { String(format: "%.2f", $0) })
                            .presentationCompactAdaptation(.popover)
                            .lavenderPanel()
                    }
                Button { showMargins = true } label: { icon("rectangle.leadingthird.inset.filled") }
                    .accessibilityLabel("Marges")
                    .help("Marges")
                    .popover(isPresented: $showMargins) {
                        ValueSliderPanel(title: "Marges de la page", icon: "rectangle.leadingthird.inset.filled",
                                         value: Binding(get: { Double(model.selectedPageMargin) },
                                                        set: { model.setPageMargin(CGFloat($0)) }),
                                         range: 0...120, step: 2, format: { "\(Int($0)) pt" })
                            .onAppear { model.marginGuide = model.selectedPageMargin }
                            .onDisappear { model.marginGuide = nil }
                            .presentationCompactAdaptation(.popover)
                            .lavenderPanel()
                    }
                Button { model.toggleBullets() } label: { icon("list.bullet") }
                    .accessibilityLabel("Liste à puces")
                Menu {
                    Button("Saut de page", systemImage: "doc.badge.plus") { model.insertPageBreak(section: false) }
                    Button("Saut de section", systemImage: "rectangle.split.1x2") { model.insertPageBreak(section: true) }
                    Menu("Table des matières", systemImage: "list.bullet.indent") {
                        Button("Simple (titres)") { model.insertTableOfContents(.simple) }
                        Button("Détaillée (avec pages)") { model.insertTableOfContents(.detailed) }
                        Button("Numérotée (1., 1.1)") { model.insertTableOfContents(.numbered) }
                    }
                } label: { icon("plus.square.on.square") }
                .accessibilityLabel("Insérer")
                .help("Insérer : saut de page, saut de section, table des matières")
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

    /// Applique le style du thème d'écriture choisi (police, taille, graisse, couleur, retrait, interligne).
    @MainActor
    func apply(_ s: inout RichStyle, notebook: RichStyle? = nil, overrideFont: Bool = false, overrideSize: Bool = false) {
        let theme = WritingThemes.shared.current
        if let t = theme.styles[rawValue] {
            let align = s.align
            s = t
            s.align = align
            // Les thèmes personnels restent des choix explicites. Les thèmes
            // intégrés utilisent la base typographique choisie dans le carnet.
            if theme.builtIn, let notebook {
                if overrideFont { s.font = notebook.font }
                if overrideSize { s.size = min(96, max(6, (t.size * notebook.size / max(RichText.defaultStyle.size, 8)).rounded())) }
            }
            return
        }
        applyClassic(&s)
        if let notebook {
            if overrideFont { s.font = notebook.font }
            if overrideSize { s.size = min(96, max(6, (s.size * notebook.size / base).rounded())) }
        }
    }

    private func applyClassic(_ s: inout RichStyle) {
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
    @MainActor
    static func detect(_ s: RichStyle, notebook: RichStyle? = nil, overrideFont: Bool = false, overrideSize: Bool = false) -> ParagraphKind {
        for k in allCases {
            var t = s
            k.apply(&t, notebook: notebook, overrideFont: overrideFont, overrideSize: overrideSize)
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
    private var themes: WritingThemes { WritingThemes.shared }

    var body: some View {
        let current = ParagraphKind.detect(model.typingStyle, notebook: model.notebookTypingStyle, overrideFont: model.notebookMetadata?.typingFont != nil, overrideSize: model.notebookMetadata?.typingSize != nil)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Thème d'écriture").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(themes.all) { t in
                            let on = t.id == themes.currentID
                            Button { withAnimation(Motion.snappy) { themes.currentID = t.id } } label: {
                                Text(t.name)
                                    .font(NoteFonts.font(t.styles[ParagraphKind.title.rawValue]?.font, size: 14, bold: true))
                                    .padding(.horizontal, 12).frame(height: 32)
                                    .foregroundStyle(on ? Theme.panel : Theme.ink)
                                    .background(on ? Theme.ink : Theme.card, in: Capsule())
                            }
                            .contextMenu {
                                Button("Dupliquer", systemImage: "plus.square.on.square") { themes.duplicate(t) }
                                if !t.builtIn {
                                    Button("Supprimer", systemImage: "trash", role: .destructive) { themes.delete(t.id) }
                                }
                            }
                        }
                    }
                }
                Text("Styles").font(.headline).padding(.top, 8).padding(.bottom, 4)
                ForEach(ParagraphKind.allCases) { k in
                    let preview = styled(k)
                    Button {
                        model.applyRichStyle(paragraph: true) { k.apply(&$0, notebook: model.notebookTypingStyle, overrideFont: model.notebookMetadata?.typingFont != nil, overrideSize: model.notebookMetadata?.typingSize != nil) }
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
                    .accessibilityIdentifier("style.\(k.rawValue)")
                    .contextMenu {
                        Button("Redéfinir avec le texte du curseur", systemImage: "arrow.triangle.2.circlepath") {
                            themes.redefine(k, as: model.typingStyle)
                        }
                    }
                }
                Text("Le style s'applique au paragraphe du curseur. Appui long sur un style : le redéfinir avec le texte du curseur (ton propre thème est créé). Appui long sur un thème : dupliquer ou supprimer.")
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
        k.apply(&s, notebook: model.notebookTypingStyle, overrideFont: model.notebookMetadata?.typingFont != nil, overrideSize: model.notebookMetadata?.typingSize != nil)
        return s
    }
}

/// Choix de la police, chaque police affichée dans son propre dessin.
struct FontPanel: View {
    let selected: String
    let onPick: (String) -> Void
    @State private var search = ""
    private var fonts: [NoteFont] {
        search.isEmpty ? NoteFonts.all : NoteFonts.all.filter { $0.label.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Police").font(.headline)
            TextField("Rechercher une police", text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(fonts) { f in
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
            }
        }
        .padding(16)
        .foregroundStyle(Theme.ink)
        .frame(width: 320)
        .frame(maxHeight: 560)
    }
}

/// Taille du texte : tailles prêtes (un toucher) et grand curseur.
struct TextSizePanel: View {
    let model: NotebookEditorModel
    static let presets: [CGFloat] = [10, 12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64]
    private let grid = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        let size = model.typingStyle.size
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Taille du texte", systemImage: "textformat.size").font(.headline)
                Spacer()
                Text("\(Int(size.rounded())) pt").font(.title3.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
                    .animation(Motion.snappy, value: size)
            }
            LazyVGrid(columns: grid, spacing: 8) {
                ForEach(Self.presets, id: \.self) { p in
                    let on = abs(size - p) < 0.5
                    Button { model.applyRichStyle(persistTypography: true) { $0.size = p } } label: {
                        Text("\(Int(p))")
                            .font(.system(size: min(9 + p * 0.25, 22), weight: on ? .bold : .medium))
                            .frame(maxWidth: .infinity).frame(height: 38)
                            .foregroundStyle(on ? Theme.panel : Theme.ink)
                            .background(on ? Theme.ink : Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            Slider(value: Binding(get: { Double(model.typingStyle.size) },
                                  set: { v in model.applyRichStyle(persistTypography: true) { $0.size = CGFloat(v.rounded()) } }),
                   in: Double(RichTextToolbar.sizeRange.lowerBound)...Double(RichTextToolbar.sizeRange.upperBound))
            HStack {
                Text("\(Int(RichTextToolbar.sizeRange.lowerBound))"); Spacer(); Text("\(Int(RichTextToolbar.sizeRange.upperBound))")
            }
            .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6))
            Text("S'applique au texte sélectionné, ou à ce que tu vas taper.")
                .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6))
        }
        .foregroundStyle(Theme.ink)
        .padding(18)
        .frame(width: 320)
    }
}

/// Curseur avec sa valeur affichée (interligne, marges).
struct ValueSliderPanel: View {
    let title: String
    let icon: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.headline)
                Spacer()
                Text(format(value)).font(.title3.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
                    .animation(Motion.snappy, value: value)
            }
            Slider(value: $value, in: range, step: step)
            HStack {
                Text(format(range.lowerBound)); Spacer(); Text(format(range.upperBound))
            }
            .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6))
        }
        .foregroundStyle(Theme.ink)
        .padding(18)
        .frame(width: 300)
    }
}

// MARK: - Thèmes d'écriture (pages clavier)

/// Jeu de styles (Titre, Sous-titre, Titre 1…) : intégré ou enregistré par l'utilisateur.
struct WritingTheme: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var builtIn = false
    var styles: [String: RichStyle]           // clé : ParagraphKind.rawValue

    static func make(id: String, name: String, font: String, title: String, heading: String, text: String,
                     muted: String, titleScale: CGFloat = 2) -> WritingTheme {
        let base = max(RichText.defaultStyle.size, 8)
        func st(_ size: CGFloat, bold: Bool = false, italic: Bool = false, color: String, indent: CGFloat = 0,
                line: CGFloat = 1.2) -> RichStyle {
            var s = RichStyle()
            s.font = font; s.size = size.rounded(); s.bold = bold; s.italic = italic; s.colorHex = color
            s.indent = indent; s.lineMultiple = line
            return s
        }
        return WritingTheme(id: id, name: name, builtIn: true, styles: [
            ParagraphKind.title.rawValue: st(base * titleScale, bold: true, color: title, line: 1.05),
            ParagraphKind.subtitle.rawValue: st(base * 1.35, color: muted, line: 1.1),
            ParagraphKind.heading1.rawValue: st(base * 1.45, bold: true, color: heading, line: 1.1),
            ParagraphKind.heading2.rawValue: st(base * 1.15, bold: true, color: text, line: 1.15),
            ParagraphKind.body.rawValue: st(base, color: text),
            ParagraphKind.quote.rawValue: st(base, italic: true, color: muted, indent: 28),
            ParagraphKind.caption.rawValue: st(base * 0.8, color: muted, line: 1.15),
        ])
    }
}

@MainActor @Observable
final class WritingThemes {
    static let shared = WritingThemes()
    private let customKey = "keyboard.themes"
    private let currentKey = "keyboard.theme"

    var builtIns: [WritingTheme] {
        [WritingTheme.make(id: "classique", name: "Classique", font: "system", title: "#1E2430", heading: "#2E5BBA",
                           text: "#1E2430", muted: "#5B6472"),
         WritingTheme.make(id: "elegant", name: "Élégant", font: "system-serif", title: "#544575", heading: "#7A4FB3",
                           text: "#2B2635", muted: "#7B7390"),
         WritingTheme.make(id: "moderne", name: "Moderne", font: "Avenir Next", title: "#0F172A", heading: "#1F7A6D",
                           text: "#1E293B", muted: "#64748B", titleScale: 2.2),
         WritingTheme.make(id: "manuscrit", name: "Manuscrit", font: "Noteworthy", title: "#2E5BBA", heading: "#C2502E",
                           text: "#1E2430", muted: "#8A6A55"),
         WritingTheme.make(id: "nuit", name: "Papier Nuit", font: "system", title: "#F2EAF4", heading: "#C8BCE6",
                           text: "#E8E2D6", muted: "#A9A3B8")]
    }
    private(set) var custom: [WritingTheme] = []
    var currentID: String { didSet { UserDefaults.standard.set(currentID, forKey: currentKey) } }

    var all: [WritingTheme] { custom + builtIns }
    var current: WritingTheme { all.first { $0.id == currentID } ?? builtIns[0] }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: customKey), let list = try? JSONDecoder().decode([WritingTheme].self, from: data) {
            custom = list
        }
        currentID = d.string(forKey: currentKey) ?? "classique"
    }

    private func save() {
        if let data = try? JSONEncoder().encode(custom) { UserDefaults.standard.set(data, forKey: customKey) }
    }

    /// Redéfinit un style du thème courant. Un thème intégré n'est jamais modifié : une copie personnelle est créée.
    func redefine(_ kind: ParagraphKind, as style: RichStyle) {
        var theme = current
        theme.styles[kind.rawValue] = style
        if theme.builtIn {
            theme.id = UUID().uuidString
            theme.name = "Mon thème \(custom.count + 1)"
            theme.builtIn = false
            custom.append(theme)
        } else if let i = custom.firstIndex(where: { $0.id == theme.id }) {
            custom[i] = theme
        }
        save()
        currentID = theme.id
    }

    func duplicate(_ t: WritingTheme) {
        var c = t
        c.id = UUID().uuidString; c.name = t.name + " (copie)"; c.builtIn = false
        custom.append(c)
        save()
        currentID = c.id
    }

    func delete(_ id: String) {
        custom.removeAll { $0.id == id }
        save()
        if currentID == id { currentID = "classique" }
    }
}
