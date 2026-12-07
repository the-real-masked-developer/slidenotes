import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Pages « écriture clavier »

    var notebookTypingStyle: RichStyle {
        var style = RichText.defaultStyle
        if let font = document?.typingFont { style.font = font }
        if let size = document?.typingSize, size.isFinite { style.size = min(96, max(6, size)) }
        return style
    }

    func setNotebookTypography(font: String?, size: CGFloat?) {
        store.setNotebookTypography(font: font, size: size, for: docID)
    }
    private func requestRichFocus(_ page: UUID, location: Int) {
        richFocusSequence += 1
        richFocus = RichFocus(page: page, location: location, token: richFocusSequence)
    }
    var textEditing: Bool { activeRichPage != nil }
    var marginPageID: UUID? { activeRichPage ?? currentPageID }
    func explicitPageMargin(_ id: UUID) -> CGFloat? {
        if let pending = marginDrafts[id] { return pending }
        return slide(id)?.keyboardMargin
    }

    func pageMargin(_ id: UUID) -> CGFloat { RichText.pageMargin(explicitPageMargin(id)) }
    var selectedPageMargin: CGFloat { marginPageID.map { pageMargin($0) } ?? 0 }

    var snapshotMargins: [UUID: CGFloat] {
        Dictionary(uniqueKeysWithValues: pageIDs.compactMap { id in
            explicitPageMargin(id).map { (id, $0) }
        })
    }

    func setPageMargin(_ value: CGFloat) {
        guard let id = marginPageID, slide(id)?.isKeyboard == true else { return }
        guard activeTextView?.markedTextRange == nil else { return }
        flushPendingRichEdit?()
        let margin = RichText.pageMargin(value)
        marginGuide = margin
        guard explicitPageMargin(id) != margin else { return }
        marginDrafts.updateValue(margin, forKey: id)
        let tv = activeRichPage == id ? activeTextView : nil
        let sel = tv?.selectedRange ?? NSRange(location: 0, length: 0)
        let kept = richTextChanged(id, tv?.attributedText ?? richText(id), cursor: sel.location, followCursor: false)
        if let tv {
            tv.attributedText = kept
            let start = min(sel.location, kept.length)
            tv.selectedRange = NSRange(location: start, length: min(sel.length, kept.length - start))
            tv.typingAttributes = typingStyle.attributes
        }
        scheduleRichSave()
    }
    var currentIsKeyboard: Bool { currentPageID.flatMap(slide)?.isKeyboard ?? false }

    func richText(_ id: UUID) -> NSAttributedString {
        if let r = richCache[id] { return r }
        let r = RichText.decode(slide(id)?.richText)
        richCache[id] = r
        return r
    }

    private func richSize(_ id: UUID) -> CGSize {
        let s = slide(id)
        return RichText.textSize(pageWidth: s?.pageWidth ?? PageMetrics.width, pageHeight: s?.pageMinHeight ?? PageMetrics.minHeight, pageMargin: pageMargin(id))
    }

    func storeRich(_ id: UUID, _ text: NSAttributedString) {
        richCache[id] = NSAttributedString(attributedString: text)
        richDirty.insert(id)
    }

    private func nextKeyboardPage(after id: UUID) -> UUID? {
        guard let i = indexOfPage(id), pageIDs.indices.contains(i + 1) else { return nil }
        let n = pageIDs[i + 1]
        return slide(n)?.isKeyboard == true ? n : nil
    }

    /// Le texte d'une page clavier a changé : il « coule » de page en page. Le surplus passe à la page suivante
    /// (créée si besoin) ; s'il reste de la place, le texte de la page suivante remonte.
    /// Renvoie le texte qui reste sur cette page.
    @discardableResult
    func richTextChanged(_ id: UUID, _ text: NSAttributedString, cursor: Int, followCursor: Bool = true) -> NSAttributedString {
        var pageID = id
        var current = text
        var cursorPage = id, cursorLoc = cursor
        var result = text
        var created = false
        var step = 0
        while true {
            let next = nextKeyboardPage(after: pageID)
            let combined = NSMutableAttributedString(attributedString: current)
            if let next { combined.append(richText(next)) }
            let (fit, rest) = RichText.split(combined, size: richSize(pageID))
            if step == 0 { result = fit }
            let samePage = step > 0 && richText(pageID).isEqual(to: fit)
            storeRich(pageID, fit)
            if rest.length == 0 {
                // Tout le texte de la page suivante est remonté : elle se vide, et la suite remonte à son tour.
                guard let next else { break }
                storeRich(next, NSAttributedString())
                guard let after = nextKeyboardPage(after: next), richText(after).length > 0 else { break }
                current = NSAttributedString()
                pageID = next
                step += 1
                continue
            }
            var target = next
            if target == nil {
                // Ne pas sauvegarder une redistribution incomplète (le surplus est encore en mémoire).
                target = store.addPage(to: docID, like: pageID, after: pageID)   // même page clavier (teinte, marge)
                if let t = target { richCache[t] = NSAttributedString(); created = true; reload(resetUndo: false) }
            }
            guard let t = target else {
                // Si la création échoue, garder le surplus sur la page source plutôt que le perdre.
                storeRich(pageID, combined)
                if step == 0 { result = combined }
                break
            }
            if cursorPage == pageID && cursorLoc > fit.length { cursorPage = t; cursorLoc -= fit.length }
            if samePage && richText(t).isEqual(to: rest) { break }      // plus rien ne change plus loin
            current = rest
            pageID = t
            step += 1
        }
        richVersion += 1
        scheduleRichSave()
        // Annuler / rétablir pour le clavier : un pas d'historique par pause dans la frappe.
        richCommitTask?.cancel()
        if !typingPending { typingPending = true }
        richCommitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            self?.richCommitTask = nil
            self?.typingPending = false
            self?.commit()
        }
        if followCursor, tool == .text, cursorPage != id, let i = indexOfPage(cursorPage) {
            requestRichFocus(cursorPage, location: max(cursorLoc, 0))
            scrollTo(i)
        }
        if created { invalidateThumbnails() }
        return result
    }

    /// Le texte brut de la zone est immédiatement sauvegardable ; la pagination attend une courte pause.
    func stageRichEdit(_ id: UUID, _ text: NSAttributedString) {
        storeRich(id, text)
        richCommitTask?.cancel()
        richCommitTask = nil
        typingPending = true
        scheduleRichSave()
    }

    func scheduleRichSave() {
        richSaveTask?.cancel()
        richSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flushRichText()
        }
    }

    func flushRichText() {
        richSaveTask?.cancel()
        var changes: [UUID: Data] = [:]
        for id in richDirty {
            if let t = richCache[id], pageIDs.contains(id) { changes[id] = RichText.encode(t) }
        }
        store.setRichTexts(changes, margins: marginDrafts, in: docID)
        richDirty = []
        marginDrafts = [:]
    }

    /// Mise en forme depuis la barre clavier : sur la sélection, ou pour la suite de la frappe.
    func applyRichStyle(paragraph: Bool = false, persistTypography: Bool = false, _ change: (inout RichStyle) -> Void) {
        flushPendingRichEdit?()
        let previous = typingStyle
        var next = previous
        change(&next)
        // Ne pas laisser un callback UIKit de sélection écraser le style en cours d'application.
        applyingTypingStyle = true
        defer { applyingTypingStyle = false }
        typingStyle = next
        insertionStyle = next
        if persistTypography {
            setNotebookTypography(font: previous.font != next.font ? next.font : nil,
                                  size: previous.size != next.size ? next.size : nil)
        }
        guard let tv = activeTextView, let page = activeRichPage else { return }
        let ns = tv.attributedText.string as NSString
        var range = tv.selectedRange
        if paragraph { range = ns.paragraphRange(for: range) }
        if range.length > 0 {
            let m = NSMutableAttributedString(attributedString: tv.attributedText)
            m.enumerateAttributes(in: range) { attrs, r, _ in
                var s = RichStyle.of(attrs)
                change(&s)
                m.setAttributes(s.attributes, range: r)
            }
            let sel = tv.selectedRange
            tv.attributedText = m
            tv.selectedRange = sel
            let kept = richTextChanged(page, m, cursor: sel.location)
            if kept.length != m.length { tv.attributedText = kept; tv.selectedRange = NSRange(location: min(sel.location, kept.length), length: 0) }
        }
        typingStyle = next
        tv.typingAttributes = next.attributes
    }

    /// Saut de page (ou de section : la nouvelle page commence par un titre). Le curseur passe sur la page suivante.
    func insertPageBreak(section: Bool) {
        flushPendingRichEdit?()
        guard let tv = activeTextView, let page = activeRichPage else { return }
        let m = NSMutableAttributedString(attributedString: tv.attributedText)
        let at = min(tv.selectedRange.location, m.length)
        var next = typingStyle
        if section { ParagraphKind.heading1.apply(&next, notebook: notebookTypingStyle, overrideFont: document?.typingFont != nil, overrideSize: document?.typingSize != nil) }
        let insert = NSMutableAttributedString(string: RichText.pageBreak, attributes: typingStyle.attributes)
        insert.append(NSAttributedString(string: RichText.pageStart, attributes: next.attributes))
        m.replaceCharacters(in: NSRange(location: at, length: tv.selectedRange.length), with: insert)
        if section { typingStyle = next; insertionStyle = next }
        tv.attributedText = m
        let cursor = at + insert.length
        let kept = richTextChanged(page, m, cursor: cursor)
        if kept.length != m.length { tv.attributedText = kept }
    }

    /// Table des matières des pages clavier du carnet (titres, titres 1 et 2), insérée au curseur.
    func insertTableOfContents(_ kind: TOCKind) {
        flushPendingRichEdit?()
        guard let tv = activeTextView, let page = activeRichPage else { return }
        flushRichText()
        var entries: [(level: Int, text: String, page: Int)] = []
        for (i, id) in pageIDs.enumerated() where slide(id)?.isKeyboard == true {
            let t = richText(id)
            let ns = t.string as NSString
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { sub, r, _, _ in
                guard let sub, r.length > 0 else { return }
                let clean = sub.replacingOccurrences(of: RichText.pageStart, with: "")
                    .replacingOccurrences(of: RichText.pageBreak, with: "").trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { return }
                let style = RichStyle.of(t.attributes(at: r.location, effectiveRange: nil))
                let level: Int?
                switch ParagraphKind.detect(style) {
                case .title: level = 0
                case .heading1: level = 1
                case .heading2: level = 2
                default: level = nil
                }
                if let level { entries.append((level, clean, i + 1)) }
            }
        }
        var body = typingStyle
        ParagraphKind.body.apply(&body)
        var head = body
        ParagraphKind.heading1.apply(&head)
        let out = NSMutableAttributedString(string: "Table des matières\n", attributes: head.attributes)
        if entries.isEmpty {
            out.append(NSAttributedString(string: "(Aucun titre : utilise les styles Titre, Titre 1 ou Titre 2.)\n", attributes: body.attributes))
        }
        var n1 = 0, n2 = 0
        for e in entries {
            if kind == .simple && e.level == 2 { continue }
            var line = body
            line.indent = CGFloat(max(e.level - 1, 0)) * 18
            if e.level <= 1 { line.bold = true }
            var label = e.text
            if kind == .numbered {
                if e.level <= 1 { n1 += 1; n2 = 0; label = "\(n1). " + label } else { n2 += 1; label = "\(n1).\(n2) " + label }
            }
            if kind == .detailed || kind == .numbered { label += "  ·····  \(e.page)" }
            out.append(NSAttributedString(string: label + "\n", attributes: line.attributes))
        }
        let m = NSMutableAttributedString(attributedString: tv.attributedText)
        let at = min(tv.selectedRange.location, m.length)
        m.replaceCharacters(in: NSRange(location: at, length: tv.selectedRange.length), with: out)
        tv.attributedText = m
        let kept = richTextChanged(page, m, cursor: at + out.length)
        if kept.length != m.length { tv.attributedText = kept }
    }

    /// Puces : ajoute ou retire « • » au début des paragraphes sélectionnés.
    func toggleBullets() {
        flushPendingRichEdit?()
        guard let tv = activeTextView, let page = activeRichPage else { return }
        let m = NSMutableAttributedString(attributedString: tv.attributedText)
        let ns = m.string as NSString
        let range = ns.paragraphRange(for: tv.selectedRange)
        var starts: [Int] = []
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, r, _, _ in starts.append(r.location) }
        if starts.isEmpty { starts = [range.location] }
        let allBulleted = starts.allSatisfy { ns.length >= $0 + 2 && ns.substring(with: NSRange(location: $0, length: 2)) == "• " }
        var shift = 0
        for s in starts {
            let at = s + shift
            if allBulleted {
                m.deleteCharacters(in: NSRange(location: at, length: 2)); shift -= 2
            } else if !(m.length >= at + 2 && (m.string as NSString).substring(with: NSRange(location: at, length: 2)) == "• ") {
                var style = at < m.length ? RichStyle.of(m.attributes(at: at, effectiveRange: nil)) : typingStyle
                style.bullet = true
                m.insert(NSAttributedString(string: "• ", attributes: style.attributes), at: at); shift += 2
            }
        }
        let cursor = max(0, min(tv.selectedRange.location + (allBulleted ? -2 : 2), m.length))
        tv.attributedText = m
        tv.selectedRange = NSRange(location: cursor, length: 0)
        let kept = richTextChanged(page, m, cursor: cursor)
        if kept.length != m.length { tv.attributedText = kept }
    }

    /// Nouvelle page clavier : on passe directement en écriture au clavier.
    func startTyping(on page: UUID) {
        tool = .text
        requestRichFocus(page, location: richText(page).length)
    }

}
