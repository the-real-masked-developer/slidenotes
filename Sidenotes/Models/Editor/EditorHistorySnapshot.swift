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
                  EditorInkFingerprint.compute(self.inks[id] ?? PKDrawing()) == EditorInkFingerprint.compute(inks[id] ?? PKDrawing()),
                  (self.rich[id] ?? NSAttributedString()).isEqual(to: rich[id] ?? NSAttributedString()) else { return false }
        }
        return true
    }

}
