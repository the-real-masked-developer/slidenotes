import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
        exit(1)
    }
}

let samples = ["", "A", "123456789", "Line one\nLine two\nLast", "αβγ 👩🏽‍🔬 é\n e\u{301}", String(repeating: "Diapo 1 — IL-1β\n", count: 1000)]
for sample in samples {
    for limit in [1, 2, 5, 10, 100, 6000, 15000] {
        let chunks = TextChunks.split(sample, limit: limit)
        require(chunks.joined() == sample, "lossless splitting at \(limit)")
        require(chunks.allSatisfy { !$0.isEmpty && $0.count <= limit }, "chunk bounds at \(limit)")
    }
}
require(TextChunks.split("abc", limit: 0).isEmpty, "invalid limit")
require(TextChunks.split("1234567\nabcdefgh", limit: 10).first == "1234567\n", "line boundary")

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
let library = root.appendingPathComponent("SlideScan Library", isDirectory: true)
let notebook = library.appendingPathComponent(UUID().uuidString, isDirectory: true)
let other = root.appendingPathComponent("External", isDirectory: true)
let similar = root.appendingPathComponent("SlideScan Library copy", isDirectory: true)
let backup = library.appendingPathComponent("Sauvegardes", isDirectory: true)
try FileManager.default.createDirectory(at: notebook, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: similar, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
require(BackupDestination.resolve(library, library: library).path == backup.path, "library root")
require(BackupDestination.resolve(notebook, library: library).path == notebook.appendingPathComponent("Sauvegardes").path, "notebook root")
require(BackupDestination.resolve(backup, library: library).path == backup.path, "no nested backups")
require(BackupDestination.resolve(other, library: library).path == other.path, "external folder")
require(BackupDestination.resolve(similar, library: library).path == similar.path, "similar prefix")
let alias = root.appendingPathComponent("Alias", isDirectory: true)
try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: library)
require(BackupDestination.resolve(alias, library: library).resolvingSymlinksInPath().path == backup.resolvingSymlinksInPath().path, "library alias")
print("PASS: lossless text chunks, Unicode, limits, line boundaries and backup destinations")
