import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Recherche

struct NotebookSearchView: View {
    let model: NotebookEditorModel
    let onSelect: (Int) -> Void
    @State private var query = ""

    private struct Hit: Identifiable {
        let id: Int
        let snippet: String
    }

    private var hits: [Hit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return model.pageIDs.enumerated().compactMap { i, id in
            guard let slide = model.slide(id) else { return nil }
            let texts = [slide.text] + (model.pagePhotos[id] ?? slide.photos).map(\.text)
                + (model.textBoxes[id] ?? []).map(\.text) + slide.blocks.map(\.text)
            let all = texts.joined(separator: " · ")
            guard let r = all.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            let start = all.index(r.lowerBound, offsetBy: -40, limitedBy: all.startIndex) ?? all.startIndex
            let end = all.index(r.upperBound, offsetBy: 60, limitedBy: all.endIndex) ?? all.endIndex
            let snippet = (start > all.startIndex ? "…" : "") + all[start..<end].replacingOccurrences(of: "\n", with: " ") + (end < all.endIndex ? "…" : "")
            return Hit(id: i, snippet: snippet)
        }
    }

    var body: some View {
        NavigationStack {
            List(hits) { hit in
                Button { onSelect(hit.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Page \(hit.id + 1)").font(.subheadline.bold())
                        Text(hit.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .foregroundStyle(.primary)
            }
            .overlay {
                if query.count >= 2 && hits.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Texte des diapos et zones de texte")
            .navigationTitle("Rechercher")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

