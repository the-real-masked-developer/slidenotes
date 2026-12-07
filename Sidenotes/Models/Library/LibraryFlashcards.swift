import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

extension LibraryStore {
    // MARK: Flashcards

    func saveDeck(_ deck: FlashcardDeck, in docID: UUID) {
        guard let i = index(docID) else { return }
        if let j = documents[i].decks.firstIndex(where: { $0.id == deck.id }) { documents[i].decks[j] = deck }
        else { documents[i].decks.insert(deck, at: 0) }
        persist(i)
    }

    func deleteDeck(_ deckID: UUID, in docID: UUID) {
        guard let i = index(docID) else { return }
        documents[i].decks.removeAll { $0.id == deckID }
        persist(i)
    }

}
