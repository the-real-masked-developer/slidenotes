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
    @ObservationIgnored var richSaveTask: Task<Void, Never>?
    @ObservationIgnored weak var activeTextView: UITextView?
    var richVersion = 0
    var richReloadToken = 0
    @ObservationIgnored var richCommitTask: Task<Void, Never>?
    var activeRichPage: UUID?
    var typingStyle = RichText.defaultStyle
    @ObservationIgnored var insertionStyle: RichStyle?
    @ObservationIgnored var applyingTypingStyle = false
    var richFocus: EditorRichFocus?
    @ObservationIgnored private var focusSequence = 0
    @ObservationIgnored var flushPendingRichEdit: (() -> Void)?
    var marginGuide: CGFloat?
    var marginDrafts: [UUID: CGFloat?] = [:]
    var typingPending = false

    func requestFocus(page: UUID, location: Int) {
        focusSequence += 1
        richFocus = EditorRichFocus(page: page, location: location, token: focusSequence)
    }

    func text(for page: UUID, load: () -> NSAttributedString) -> NSAttributedString {
        if let text = cachedTexts[page] { return text }
        let text = load()
        cachedTexts[page] = text
        return text
    }

    func stage(_ text: NSAttributedString, page: UUID) {
        cachedTexts[page] = NSAttributedString(attributedString: text)
        dirtyPages.insert(page)
    }

    func initializeEmptyPage(_ page: UUID) { cachedTexts[page] = NSAttributedString() }

    func resetPage(_ page: UUID) {
        cachedTexts[page] = NSAttributedString()
        dirtyPages.remove(page)
    }

    func discardCleanCache() {
        cachedTexts = cachedTexts.filter { dirtyPages.contains($0.key) }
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
        dirtyPages.removeAll()
        marginDrafts = [:]
    }
}
