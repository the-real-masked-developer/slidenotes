import SwiftUI
import PencilKit
import Observation

struct EditorRichFocus: Equatable { var page: UUID; var location: Int; var token: Int }

/// Cache et session clavier indépendants. Les commandes de création de pages
/// restent dans le coordinateur ; aucune référence inverse à celui-ci.
@MainActor @Observable
final class EditorRichTextController {
    @ObservationIgnored private(set) var cachedTexts: [UUID: NSAttributedString] = [:]
    @ObservationIgnored private(set) var dirtyPages: Set<UUID> = []
    @ObservationIgnored private let pageRevisions = PageObservationRevisions()
    @ObservationIgnored private var richSaveTask: Task<Void, Never>?
    @ObservationIgnored weak var activeTextView: UITextView?
    var richVersion = 0
    var richReloadToken = 0
    @ObservationIgnored private var richCommitTask: Task<Void, Never>?
    var activeRichPage: UUID?
    var typingStyle = RichText.defaultStyle
    @ObservationIgnored var insertionStyle: RichStyle?
    @ObservationIgnored var applyingTypingStyle = false
    @ObservationIgnored private let focus = EditorScopedFocus<EditorRichFocus>(key: { $0.page })
    var richFocus: EditorRichFocus? {
        get { focus.current }
        set { focus.set(newValue) }
    }
    func focus(on page: UUID) -> EditorRichFocus? { focus.value(for: page) }
    @ObservationIgnored private var focusSequence = 0
    @ObservationIgnored var flushPendingRichEdit: (() -> Void)?
    var marginGuide: CGFloat?
    @ObservationIgnored private(set) var saveGeneration: UInt64 = 0
    var marginDrafts: [UUID: CGFloat?] = [:] {
        didSet { if oldValue != marginDrafts { saveGeneration &+= 1 } }
    }
    var typingPending = false

    func requestFocus(page: UUID, location: Int) {
        focusSequence += 1
        richFocus = EditorRichFocus(page: page, location: location, token: focusSequence)
    }

    func text(for page: UUID, load: () -> NSAttributedString) -> NSAttributedString {
        _ = pageRevisions.key(for: page)
        if let text = cachedTexts[page] { return text }
        let text = load()
        cachedTexts[page] = text
        return text
    }

    func stage(_ text: NSAttributedString, page: UUID) {
        saveGeneration &+= 1
        if cachedTexts[page]?.isEqual(to: text) != true {
            cachedTexts[page] = NSAttributedString(attributedString: text)
            pageRevisions.invalidate(page)
        }
        dirtyPages.insert(page)
    }

    func initializeEmptyPage(_ page: UUID) { cachedTexts[page] = NSAttributedString(); pageRevisions.invalidate(page) }

    func resetPage(_ page: UUID) {
        saveGeneration &+= 1
        cachedTexts[page] = NSAttributedString()
        dirtyPages.remove(page)
        pageRevisions.invalidate(page)
    }

    func discardCleanCache() {
        cachedTexts = cachedTexts.filter { dirtyPages.contains($0.key) }
        pageRevisions.invalidateAll()
    }

    func encodedChanges(activePages: [UUID]) -> [UUID: Data] {
        guard !dirtyPages.isEmpty else { return [:] }
        let active = Set(activePages)
        var changes: [UUID: Data] = [:]
        for id in dirtyPages where active.contains(id) {
            if let text = cachedTexts[id] { changes[id] = RichText.encode(text) }
        }
        return changes
    }

    func markFlushed() {
        saveGeneration &+= 1
        dirtyPages.removeAll()
        marginDrafts = [:]
    }
    struct PaginationResult {
        let text: NSAttributedString
        let cursorPage: UUID
        let cursorLocation: Int
        let createdPage: Bool
    }

    /// Les ports sont synchrones et non échappants : la pagination ne connaît
    /// ni le dépôt de carnets, ni la navigation, ni le modèle de l'éditeur.
    func paginate(page id: UUID, text: NSAttributedString, cursor: Int,
                  nextPage: (UUID) -> UUID?, loadText: (UUID) -> NSAttributedString,
                  size: (UUID) -> CGSize, createPage: (UUID) -> UUID?) -> PaginationResult {
        func loaded(_ page: UUID) -> NSAttributedString {
            self.text(for: page) { loadText(page) }
        }
        var pageID = id
        var current = text
        var cursorPage = id, cursorLoc = cursor
        var result = text
        var created = false
        var step = 0
        while true {
            let next = nextPage(pageID)
            let combined = NSMutableAttributedString(attributedString: current)
            if let next { combined.append(loaded(next)) }
            let (fit, rest) = RichText.split(combined, size: size(pageID))
            if step == 0 { result = fit }
            let samePage = step > 0 && loaded(pageID).isEqual(to: fit)
            stage(fit, page: pageID)
            if rest.length == 0 {
                // Tout le texte de la page suivante est remonté : elle se vide, et la suite remonte à son tour.
                guard let next else { break }
                stage(NSAttributedString(), page: next)
                guard let after = nextPage(next), loaded(after).length > 0 else { break }
                current = NSAttributedString()
                pageID = next
                step += 1
                continue
            }
            var target = next
            if target == nil {
                // Ne pas sauvegarder une redistribution incomplète (le surplus est encore en mémoire).
                target = createPage(pageID)
                if let target { initializeEmptyPage(target); created = true }
            }
            guard let t = target else {
                // Si la création échoue, garder le surplus sur la page source plutôt que le perdre.
                stage(combined, page: pageID)
                if step == 0 { result = combined }
                break
            }
            if cursorPage == pageID && cursorLoc > fit.length { cursorPage = t; cursorLoc -= fit.length }
            if samePage && loaded(t).isEqual(to: rest) { break }      // plus rien ne change plus loin
            current = rest
            pageID = t
            step += 1
        }
        return PaginationResult(text: result, cursorPage: cursorPage, cursorLocation: cursorLoc, createdPage: created)
    }

    func scheduleCommit(_ action: @escaping @MainActor () -> Void) {
        richCommitTask?.cancel()
        if !typingPending { typingPending = true }
        richCommitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled, let self else { return }
            self.richCommitTask = nil
            self.typingPending = false
            action()
        }
    }

    @discardableResult
    func cancelCommit() -> Bool {
        guard let task = richCommitTask else { return false }
        task.cancel()
        richCommitTask = nil
        return true
    }

    func scheduleSave(_ action: @escaping @MainActor () async -> Void) {
        richSaveTask?.cancel()
        richSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.richSaveTask = nil
            await action()
        }
    }

    func cancelSave() {
        richSaveTask?.cancel()
        richSaveTask = nil
    }

    func pageVersion(_ page: UUID) -> Int { pageRevisions.localVersion(for: page) }
    func pageKey(_ page: UUID) -> String { pageRevisions.key(for: page) }
    func retainPages(_ pages: Set<UUID>) {
        pageRevisions.retainPages(pages)
        focus.retainKeys(pages)
        // Les textes non confirmés restent protégés même après suppression.
        cachedTexts = cachedTexts.filter { pages.contains($0.key) || dirtyPages.contains($0.key) }
    }

}
