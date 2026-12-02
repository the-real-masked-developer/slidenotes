import Foundation

/// Découpe sans perte de caractères, avec préférence pour une frontière de ligne.
enum TextChunks {
    static func split(_ text: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var result: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex, let newline = text[start..<end].lastIndex(of: "\n"),
               text.distance(from: start, to: newline) > limit / 2 {
                end = text.index(after: newline)
            }
            result.append(String(text[start..<end]))
            start = end
        }
        return result
    }
}

/// Le sous-dossier évite de mélanger les archives et les documents actifs.
enum BackupDestination {
    static func resolve(_ selected: URL, library: URL) -> URL {
        let source = library.standardizedFileURL.resolvingSymlinksInPath()
        let chosen = selected.standardizedFileURL.resolvingSymlinksInPath()
        let isNotebookFolder = chosen.deletingLastPathComponent().path == source.path
            && UUID(uuidString: chosen.lastPathComponent) != nil
        return chosen.path == source.path || isNotebookFolder
            ? selected.appendingPathComponent("Sauvegardes", isDirectory: true) : selected
    }
}
