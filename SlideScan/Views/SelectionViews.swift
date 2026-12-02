import SwiftUI

/// Rendu de la sélection (pour l'aperçu pendant le déplacement / redimensionnement).
struct SelectionPreviewContent: View {
    let selection: NotebookEditorModel.Selection
    let ink: UIImage?
    let files: [UUID: UIImage]

    var body: some View {
        let o = selection.bounds.origin
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(selection.images) { img in
                if let ui = files[img.id] {
                    Image(uiImage: ui).resizable()
                        .frame(width: img.width, height: img.height)
                        .position(x: img.center.x - o.x, y: img.center.y - o.y)
                }
            }
            ForEach(selection.photos) { photo in
                PhotoElementView(photo: photo, image: files[photo.id])
                    .position(x: photo.frame.midX - o.x, y: photo.frame.midY - o.y)
            }
            ForEach(selection.boxes) { box in
                Text(box.text)
                    .font(.system(size: box.fontSize))
                    .foregroundStyle(Color(hex: box.colorHex))
                    .frame(width: box.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                    .position(x: box.center.x - o.x, y: box.center.y - o.y)
            }
            if let ink { Image(uiImage: ink).resizable() }
        }
        .frame(width: selection.bounds.width, height: selection.bounds.height)
        .environment(\.colorScheme, .light)
    }
}

/// Lasso + poignées de la sélection, dans les coordonnées de la page.
struct SelectionLayer: View {
    let model: NotebookEditorModel
    let pageID: UUID
    @State private var lasso: [CGPoint] = []
    @State private var live: CGRect?
    @State private var showColors = false
    @State private var colorHex = "#1C1C1E"

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Zone de lasso : glisser pour entourer, toucher pour sélectionner une image / un texte ou désélectionner.
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("selpage"))
                    .onChanged { v in
                        if lasso.isEmpty { model.finalizeSelection() }
                        if model.lassoShape == .rectangle {
                            let o = v.startLocation, p = v.location
                            lasso = [o, CGPoint(x: p.x, y: o.y), p, CGPoint(x: o.x, y: p.y), o]
                        } else {
                            lasso.append(v.location)
                        }
                    }
                    .onEnded { _ in
                        model.select(polygon: lasso, on: pageID)
                        lasso = []
                    })
                .onTapGesture(coordinateSpace: .named("selpage")) { p in tap(p) }

            if lasso.count > 1 {
                Path { p in p.addLines(lasso) }
                    .stroke(Color.indigo, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .allowsHitTesting(false)
            }

            if let sel = model.selection, sel.pageID == pageID {
                let rect = live ?? sel.bounds
                if let img = sel.preview {
                    Image(uiImage: img).resizable()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
                Rectangle()
                    .fill(Color.indigo.opacity(0.05))
                    .overlay(Rectangle().stroke(Color.indigo, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .onTapGesture(coordinateSpace: .named("selpage")) { p in tap(p) }
                    .gesture(DragGesture(coordinateSpace: .named("selpage"))
                        .onChanged { v in live = sel.bounds.offsetBy(dx: v.translation.width, dy: v.translation.height) }
                        .onEnded { _ in if let l = live { model.transformSelection(to: l) }; live = nil })
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(.white)
                        .transition(.scale.combined(with: .opacity))
                        .overlay(Circle().stroke(Color.indigo, lineWidth: 2.5))
                        .frame(width: 18, height: 18)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .position(corner(i, of: rect))
                        .gesture(DragGesture(coordinateSpace: .named("selpage"))
                            .onChanged { v in live = resized(sel.bounds, corner: i, to: v.location) }
                            .onEnded { _ in if let l = live { model.transformSelection(to: l) }; live = nil })
                }
                // Mini-barre au-dessus ; s'il n'y a pas la place (photo en haut de page), juste à l'intérieur,
                // centrée, loin des poignées des coins.
                menu
                    .position(x: rect.midX, y: rect.minY >= 64 ? rect.minY - 34 : rect.minY + 34)
                    .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.bouncy, value: model.selection?.pageID == pageID)
        .coordinateSpace(name: "selpage")
    }

    private var menu: some View {
        HStack(spacing: 2) {
            // Une image simple : on peut lui faire lire son texte, comme une diapo.
            if let sel = model.selection, sel.images.count == 1, sel.photos.isEmpty, sel.strokes.isEmpty, sel.boxes.isEmpty {
                Button { model.convertSelectedImageToSlide() } label: {
                    Label("Lire le texte", systemImage: "text.viewfinder").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 8).frame(height: 34)
                }
                .accessibilityLabel("Lire le texte de l'image (comme une diapo)")
                Divider().frame(height: 22)
            }
            // Une seule photo de diapo sélectionnée : actions dédiées, minimalistes.
            if let sel = model.selection, sel.photos.count == 1, sel.strokes.isEmpty, sel.boxes.isEmpty, sel.images.isEmpty {
                let photo = sel.photos[0]
                Button { model.togglePhotoText(photo.id) } label: {
                    Image(systemName: photo.showText ? "text.below.photo.fill" : "text.below.photo")
                        .frame(width: 38, height: 34)
                }
                .accessibilityLabel(photo.showText ? "Masquer le texte" : "Afficher le texte")
                Button {
                    if photo.notes.isEmpty { model.generateNotes(for: photo.id) } else { model.togglePhotoNotes(photo.id) }
                } label: {
                    Image(systemName: photo.notes.isEmpty ? "note.text.badge.plus"
                                      : (photo.showNotes ? "note.text" : "note"))
                        .frame(width: 38, height: 34)
                        .symbolEffect(.bounce, value: photo.showNotes)
                }
                .accessibilityLabel(photo.notes.isEmpty ? "Générer les notes en marge"
                                    : (photo.showNotes ? "Masquer les notes en marge" : "Afficher les notes en marge"))
                Button { model.finalizeSelection(); model.photoRequest = .crop(photo.id) } label: {
                    Image(systemName: "crop").frame(width: 38, height: 34)
                }
                .accessibilityLabel("Rogner")
                Button { model.finalizeSelection(); model.photoRequest = .editText(photo.id) } label: {
                    Image(systemName: "character.cursor.ibeam").frame(width: 38, height: 34)
                }
                .accessibilityLabel("Modifier le texte")
                Button { model.finalizeSelection(); model.photoRequest = .ai(photo.id) } label: {
                    Image(systemName: "sparkles").frame(width: 38, height: 34)
                }
                .accessibilityLabel("Assistant IA")
                Divider().frame(height: 22)
            }
            Button { showColors = true } label: { Image(systemName: "paintpalette").frame(width: 38, height: 34) }
                .popover(isPresented: $showColors) {
                    ColorPaletteView(hex: Binding(get: { colorHex }, set: { colorHex = $0; model.recolorSelection($0) }))
                        .presentationCompactAdaptation(.popover)
                }
            Button { model.duplicateSelection() } label: { Image(systemName: "plus.square.on.square").frame(width: 38, height: 34) }
            Button(role: .destructive) { model.deleteSelection() } label: { Image(systemName: "trash").frame(width: 38, height: 34) }
            Button { model.dismissSelection() } label: { Image(systemName: "checkmark").frame(width: 38, height: 34) }
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(.horizontal, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .environment(\.colorScheme, .light)
    }

    /// Toucher : texte d'une diapo → le modifier ; sinon sélectionner / désélectionner.
    private func tap(_ p: CGPoint) {
        if let id = model.photoTextHit(at: p, on: pageID) {
            model.beginCaptionEdit(id, page: pageID, at: p)     // modification sur place
        } else if model.selection != nil {
            model.dismissSelection()
        } else {
            model.selectElement(at: p, on: pageID)
        }
    }

    private func corner(_ i: Int, of r: CGRect) -> CGPoint {
        switch i {
        case 0: return CGPoint(x: r.minX, y: r.minY)
        case 1: return CGPoint(x: r.maxX, y: r.minY)
        case 2: return CGPoint(x: r.maxX, y: r.maxY)
        default: return CGPoint(x: r.minX, y: r.maxY)
        }
    }

    /// Redimensionnement proportionnel depuis un coin (le coin opposé reste fixe).
    private func resized(_ b: CGRect, corner i: Int, to p: CGPoint) -> CGRect {
        let anchor = corner((i + 2) % 4, of: b)
        let w = max(b.width, 1), h = max(b.height, 1)
        let s = max(abs(p.x - anchor.x) / w, abs(p.y - anchor.y) / h, 0.1)
        let size = CGSize(width: w * s, height: h * s)
        let x = (i == 0 || i == 3) ? anchor.x - size.width : anchor.x
        let y = (i == 0 || i == 1) ? anchor.y - size.height : anchor.y
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}
