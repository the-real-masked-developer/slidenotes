import SwiftUI
import PencilKit

extension NotebookCanvas.Coordinator {
    // MARK: Toucher une diapo au doigt

    /// Actif quand le doigt n'écrit pas (stylo au Pencil) et en mode Naviguer.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === pagePress {
            // Ne pas voler les appuis longs de sélection de texte ou les objets.
            guard !blocksInk, !toolOptionsOpen, model.selection == nil, model.captionEdit == nil,
                  !model.fingerDrawing || !drawMode || liveMode else { return false }
            for (id, cell) in cells {
                let p = g.location(in: cell)
                if cell.bounds.contains(p) {
                    let q = CGPoint(x: p.x / zoom, y: p.y / zoom)
                    if model.tool == .lasso {
                        guard let object = model.directMedia(at: q, on: id) else { return false }
                        return model.tables(id).contains { $0.id == object }
                    }
                    return model.directMedia(at: q, on: id) != nil || !model.hasObject(at: q, on: id, includeLectureNotes: false)
                }
            }
            return false
        }
        guard g === fingerTap else { return true }
        return toolOptionsOpen || (model.selection != nil && model.objectMode)
            || ((drawMode && !model.fingerDrawing) || model.tool == .hand)
            || (model.tool == .text && model.currentIsKeyboard)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === fingerTap || g === pagePress && other === gpen.gesture
            || g === pencilHover || other === pencilHover
            || g === eraserGesture || other === eraserGesture
            || g is PencilSeenGesture
            || ((g as? UITapGestureRecognizer)?.numberOfTouchesRequired ?? 1) > 1
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === pagePress {
            var view = touch.view
            while let v = view {
                if v is UITextView || v is UITextField || v is UIControl { return false }
                view = v.superview
            }
        }
        return true
    }

    @objc func pageLongPress(_ g: UILongPressGestureRecognizer) {
        guard let scroll else { return }
        if let drag = directMediaPress {
            switch g.state {
            case .changed, .ended:
                if let cell = cells[drag.page] {
                    let p = g.location(in: cell)
                    model.updateDirectMediaDrag(dx: (p.x - drag.start.x) / zoom, dy: (p.y - drag.start.y) / zoom)
                    if g.state == .ended {
                        directMediaPress = nil
                        model.finishDirectMediaDrag(cancelled: false)
                    }
                } else {
                    directMediaPress = nil
                    model.finishDirectMediaDrag(cancelled: true)
                }
            case .cancelled, .failed:
                directMediaPress = nil
                model.finishDirectMediaDrag(cancelled: true)
            default: break
            }
            return
        }
        guard g.state == .began else { return }
        for (id, cell) in cells {
            let p = g.location(in: cell)
            guard cell.bounds.contains(p) else { continue }
            gpen.gesture.cancelFingerGesture()
            let point = CGPoint(x: p.x / zoom, y: p.y / zoom)
            if model.beginDirectMediaDrag(at: point, on: id) {
                directMediaPress = (id, p)
                return
            }
            menuPage = (id, point)
            pageMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: g.location(in: scroll)))
            return
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let (page, point) = menuPage else { return nil }
        var actions: [UIMenuElement] = [
            UIAction(title: "Coller", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                self?.model.paste(on: page, at: point)
            },
            UIAction(title: "Ajouter un lien", image: UIImage(systemName: "link")) { [weak self] _ in
                self?.onAddLink?(page, point)
            }
        ]
        if let region = model.noteRegion(at: point, on: page) {
            let local = model.noteOverride(on: page, region: region)
            let style = model.lectureNoteAppearance.resolved(local)
            actions.append(UIMenu(title: "Aspect du bloc de notes", options: .displayInline, children: [
                UIAction(title: "Fond", image: UIImage(systemName: "square.fill"), state: style.fill ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    var value = self.model.noteOverride(on: page, region: region) ?? LectureNoteOverride()
                    value.fill = !self.model.lectureNoteAppearance.resolved(value).fill
                    self.model.setNoteOverride(value, on: page, region: region)
                },
                UIAction(title: "Bordures", image: UIImage(systemName: "square"), state: style.border ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    var value = self.model.noteOverride(on: page, region: region) ?? LectureNoteOverride()
                    value.border = !self.model.lectureNoteAppearance.resolved(value).border
                    self.model.setNoteOverride(value, on: page, region: region)
                },
                UIAction(title: "Suivre les réglages du carnet", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                    self?.model.setNoteOverride(nil, on: page, region: region)
                }
            ]))
        }
        return UIMenu(children: actions)
    }

    @objc func undoTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, model.tapUndo else { return }
        if model.canUndo { model.undo(); model.toast = "↶ Annulé" } else { model.toast = "Rien à annuler" }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @objc func redoTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, model.tapUndo else { return }
        if model.canRedo { model.redo(); model.toast = "↷ Rétabli" } else { model.toast = "Rien à rétablir" }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func focusKeyboardEditor(in view: UIView, from gesture: UITapGestureRecognizer) {
        guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
        let point = gesture.location(in: view)
        guard view.bounds.contains(point) else { return }
        if let text = view as? UITextView,
           text.accessibilityIdentifier == "keyboard.editor" {
            guard text.window != nil, text.isEditable, text.isSelectable,
                  !text.isFirstResponder, text.markedTextRange == nil else { return }
            if text.becomeFirstResponder(), let position = text.closestPosition(to: point) {
                text.selectedTextRange = text.textRange(from: position, to: position)
            }
            return
        }
        for child in view.subviews.reversed() {
            focusKeyboardEditor(in: child, from: gesture)
        }
    }

    @objc func fingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        if toolOptionsOpen {
            toolOptionsOpen = false
            onDismissToolOptions?()
            return
        }
        for (id, cell) in cells {
            let p = g.location(in: cell)
            guard cell.bounds.contains(p) else { continue }
            if let selection = model.selection, model.objectMode {
                if selection.pageID != id { model.dismissSelection() }
                return
            }
            let pagePoint = CGPoint(x: p.x / zoom, y: p.y / zoom)
            if model.tool == .text && model.slide(id)?.isKeyboard == true {
                if model.hasPhotoOrImage(at: pagePoint, on: id)
                    || (model.textBoxes[id] ?? []).contains(where: {
                        NotebookEditorModel.frame(of: $0, pageHeight: model.slide(id)?.pageMinHeight ?? PageMetrics.minHeight).contains(pagePoint)
                    }) {
                    model.activeTextView?.resignFirstResponder()
                    model.touchPhoto(at: pagePoint, on: id)
                } else if !blocksInk,
                          !model.hasObject(at: pagePoint, on: id, includeLectureNotes: false) {
                    // UIKit garde la sélection et les gestes natifs quand le champ
                    // a déjà le focus. Sur un premier toucher, SwiftUI peut avoir
                    // livré le tap au conteneur plutôt qu'au UITextView (SDK récent).
                    // Secours limité au champ de la page réellement touchée.
                    focusKeyboardEditor(in: cell.host.view, from: g)
                }
            } else {
                model.touchPhoto(at: pagePoint, on: id)
            }
            return
        }
    }

}
