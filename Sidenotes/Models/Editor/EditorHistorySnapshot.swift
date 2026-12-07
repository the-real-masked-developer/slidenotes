import UIKit
import PencilKit

struct EditorHistorySnapshot {
    var inks: [UUID: PKDrawing]
    var rich: [UUID: NSAttributedString] = [:]
    var boxes: [UUID: [TextBox]]
    var images: [UUID: [PageImage]]
    var photos: [UUID: [SlidePhoto]]
    var tables: [UUID: [PageTable]] = [:]
    var margins: [UUID: CGFloat] = [:]
}

@MainActor
extension EditorHistorySnapshot {
    func matches(pages: [UUID], inks: [UUID: PKDrawing], rich: [UUID: NSAttributedString],
                 boxes: [UUID: [TextBox]], images: [UUID: [PageImage]], photos: [UUID: [SlidePhoto]],
                 tables: (UUID) -> [PageTable], margin: (UUID) -> CGFloat?) -> Bool {
        for id in pages {
            guard (self.boxes[id] ?? []) == (boxes[id] ?? []),
                  (self.images[id] ?? []) == (images[id] ?? []),
                  (self.photos[id] ?? []) == (photos[id] ?? []),
                  (self.tables[id] ?? []) == tables(id),
                  self.margins[id] == margin(id),
                  EditorInkEquality.same(self.inks[id] ?? PKDrawing(), inks[id] ?? PKDrawing()),
                  (self.rich[id] ?? NSAttributedString()).isEqual(to: rich[id] ?? NSAttributedString()) else { return false }
        }
        return true
    }

}

/// Les closures ne capturent que les sept deltas, jamais les carnets avant/après.
extension EditorHistorySnapshot {
    struct Delta {
        let inks: DictionaryDelta<UUID, PKDrawing>
        let rich: DictionaryDelta<UUID, NSAttributedString>
        let boxes: DictionaryDelta<UUID, [TextBox]>
        let images: DictionaryDelta<UUID, [PageImage]>
        let photos: DictionaryDelta<UUID, [SlidePhoto]>
        let tables: DictionaryDelta<UUID, [PageTable]>
        let margins: DictionaryDelta<UUID, CGFloat>

        init(before: EditorHistorySnapshot, after: EditorHistorySnapshot) {
            inks = DictionaryDelta(before: before.inks, after: after.inks, equal: EditorInkEquality.same)
            rich = DictionaryDelta(before: before.rich, after: after.rich, equal: { $0.isEqual(to: $1) })
            boxes = DictionaryDelta(before: before.boxes, after: after.boxes)
            images = DictionaryDelta(before: before.images, after: after.images)
            photos = DictionaryDelta(before: before.photos, after: after.photos)
            tables = DictionaryDelta(before: before.tables, after: after.tables)
            margins = DictionaryDelta(before: before.margins, after: after.margins)
        }

        var changedEntries: Int {
            inks.count + rich.count + boxes.count + images.count + photos.count + tables.count + margins.count
        }

        func apply(to snapshot: inout EditorHistorySnapshot, forward: Bool) {
            inks.apply(to: &snapshot.inks, forward: forward)
            rich.apply(to: &snapshot.rich, forward: forward)
            boxes.apply(to: &snapshot.boxes, forward: forward)
            images.apply(to: &snapshot.images, forward: forward)
            photos.apply(to: &snapshot.photos, forward: forward)
            tables.apply(to: &snapshot.tables, forward: forward)
            margins.apply(to: &snapshot.margins, forward: forward)
        }
    }

    static func step(_ before: Self, _ after: Self) -> UndoHistory<Self>.Step {
        let delta = Delta(before: before, after: after)
        return .init(undo: { delta.apply(to: &$0, forward: false) },
                     redo: { delta.apply(to: &$0, forward: true) })
    }
}
