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
                        .rotationEffect(.radians(img.rotation ?? 0))
                        .position(x: img.center.x - o.x, y: img.center.y - o.y)
                }
            }
            ForEach(selection.photos) { photo in
                PhotoElementView(photo: photo, image: files[photo.id])
                    .rotationEffect(.radians(photo.rotation ?? 0))
                    .position(x: photo.frame.midX - o.x, y: photo.frame.midY - o.y)
            }
            ForEach(selection.tables) { t in
                TablesLayer.single(t)
                    .rotationEffect(.radians(t.rotation ?? 0))
                    .position(x: t.frame.midX - o.x, y: t.frame.midY - o.y)
            }
            ForEach(selection.boxes) { box in
                TextBoxStaticView(box: box, offset: o)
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
    @State private var angle: Double = 0
    @State private var showTableColors: TableColorTarget?

    enum TableColorTarget: String, Identifiable { case header, border; var id: String { rawValue } }
    @State private var colorHex = "#1C1C1E"
    @State private var showTextSizes = false
    // Poignée « taille du texte » d'une photo : partie tirée et taille au début du geste.
    @State private var sizeDrag: (part: PhotoTextPart, start: CGFloat)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Zone de lasso : glisser pour entourer, toucher pour sélectionner une image / un texte ou désélectionner.
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("selpage"))
                    .onChanged { v in
                        // Hors de l'outil Lasso (objet touché au doigt) : pas de tracé de lasso.
                        guard model.tool == .lasso else { return }
                        if lasso.isEmpty { model.finalizeSelection() }
                        if model.lassoShape == .rectangle {
                            let o = v.startLocation, p = v.location
                            lasso = [o, CGPoint(x: p.x, y: o.y), p, CGPoint(x: o.x, y: p.y), o]
                        } else {
                            lasso.append(v.location)
                        }
                    }
                    .onEnded { _ in
                        guard model.tool == .lasso else { return }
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
                // Poignées et mini-barre : même taille à l'écran quel que soit le zoom de la page.
                let k = 1 / max(model.viewZoom, 0.05)
                if let img = sel.preview {
                    Image(uiImage: img).resizable()
                        .frame(width: rect.width, height: rect.height)
                        .rotationEffect(.radians(angle))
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
                // Poignée de rotation : tourne tout ce qui est sélectionné autour du centre.
                let knob = CGPoint(x: rect.midX, y: max(rect.minY - 30 * k, 16 * k))
                Path { p in p.move(to: CGPoint(x: rect.midX, y: rect.minY)); p.addLine(to: knob) }
                    .stroke(Theme.ink, lineWidth: 1.5)
                    .allowsHitTesting(false)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.white).overlay(Circle().stroke(Theme.ink, lineWidth: 2)))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .scaleEffect(k)
                    .position(knob)
                    .gesture(DragGesture(coordinateSpace: .named("selpage"))
                        .onChanged { v in
                            let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
                            let a0 = atan2(v.startLocation.y - c.y, v.startLocation.x - c.x)
                            let a1 = atan2(v.location.y - c.y, v.location.x - c.x)
                            var a = a1 - a0
                            let snap = Double.pi / 12                      // aimanté tous les 15°
                            if abs(a / snap - (a / snap).rounded()) < 0.12 { a = (a / snap).rounded() * snap }
                            angle = a
                        }
                        .onEnded { _ in model.rotateSelection(by: angle); angle = 0 })
                    .accessibilityLabel("Pivoter")
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(.white)
                        .transition(.scale.combined(with: .opacity))
                        .overlay(Circle().stroke(Color.indigo, lineWidth: 2.5))
                        .frame(width: 18, height: 18)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .scaleEffect(k)
                        .position(corner(i, of: rect))
                        .gesture(DragGesture(coordinateSpace: .named("selpage"))
                            .onChanged { v in live = resized(sel.bounds, corner: i, to: v.location) }
                            .onEnded { _ in if let l = live { model.transformSelection(to: l) }; live = nil })
                }
                // Photo seule : poignées pour agrandir / réduire son texte et ses notes, indépendamment de la photo.
                if live == nil, angle == 0, sel.photos.count == 1, sel.strokes.isEmpty, sel.boxes.isEmpty,
                   sel.images.isEmpty, sel.tables.isEmpty, (sel.photos[0].rotation ?? 0) == 0 {
                    textSizeHandles(sel.photos[0], k: k)
                }
                // Mini-barre au-dessus ; s'il n'y a pas la place (photo en haut de page), juste à l'intérieur,
                // centrée, loin des poignées des coins.
                menu
                    .scaleEffect(k)
                    .position(x: rect.midX, y: rect.minY >= 64 * k ? rect.minY - 34 * k : rect.minY + 34 * k)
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
            // Un tableau seul : ses réglages (en-tête, couleurs, lignes, colonnes, écrire dedans).
            if let sel = model.selection, sel.tables.count == 1, sel.photos.isEmpty, sel.images.isEmpty, sel.boxes.isEmpty, sel.strokes.isEmpty {
                let t = sel.tables[0]
                Button { model.updateSelectedTable { $0.headerRow.toggle() } } label: {
                    Image(systemName: t.headerRow ? "rectangle.topthird.inset.filled" : "rectangle").frame(width: 38, height: 34)
                }
                .accessibilityLabel(t.headerRow ? "Retirer l'en-tête" : "Ajouter un en-tête")
                Button { showTableColors = .header } label: {
                    Circle().fill(Color(hex: t.headerHex ?? t.colorHex).opacity(0.5)).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.gray.opacity(0.4), lineWidth: 0.5)).frame(width: 38, height: 34)
                }
                .accessibilityLabel("Couleur de l'en-tête")
                Button { showTableColors = .border } label: {
                    Circle().stroke(Color(hex: t.colorHex), lineWidth: 3).frame(width: 18, height: 18).frame(width: 38, height: 34)
                }
                .accessibilityLabel("Couleur de la bordure")
                .popover(item: $showTableColors) { target in
                    ColorPaletteView(hex: Binding(
                        get: { target == .header ? (t.headerHex ?? t.colorHex) : t.colorHex },
                        set: { h in model.updateSelectedTable { if target == .header { $0.headerHex = h } else { $0.colorHex = h } } }))
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }
                Button { model.updateSelectedTable { $0.cells.append(Array(repeating: "", count: $0.columns)) } } label: {
                    Image(systemName: "plus.rectangle").frame(width: 38, height: 34)
                }
                .accessibilityLabel("Ajouter une ligne")
                Button {
                    model.updateSelectedTable { tb in
                        let w = (tb.width / CGFloat(tb.columns + 1)).rounded()
                        tb.columnWidths = Array(repeating: w, count: tb.columns + 1)
                        for i in tb.cells.indices { tb.cells[i].append("") }
                    }
                } label: { Image(systemName: "plus.rectangle.portrait").frame(width: 38, height: 34) }
                .accessibilityLabel("Ajouter une colonne")
                Button { model.editSelectedTable() } label: {
                    Label("Écrire", systemImage: "character.cursor.ibeam").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 8).frame(height: 34)
                }
                .accessibilityLabel("Écrire dans le tableau")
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
                let hasBox = model.hasNotesBox(photo.id)
                Button {
                    if photo.notes.isEmpty { model.generateNotes(for: photo.id) } else { model.toggleNotesBox(photo.id) }
                } label: {
                    Image(systemName: photo.notes.isEmpty ? "note.text.badge.plus" : (hasBox ? "note.text" : "note"))
                        .frame(width: 38, height: 34)
                        .symbolEffect(.bounce, value: hasBox)
                }
                .accessibilityLabel(photo.notes.isEmpty ? "Générer les notes de l'IA"
                                    : (hasBox ? "Retirer la zone de notes de l'IA" : "Afficher les notes de l'IA dans une zone de texte"))
                if (photo.showText && !photo.displayedText.isEmpty) || (photo.showNotes && !photo.notes.isEmpty && photo.notesInBox != true) {
                    Button { showTextSizes = true } label: {
                        Image(systemName: "textformat.size").frame(width: 38, height: 34)
                    }
                    .accessibilityLabel("Taille du texte et des notes")
                    .popover(isPresented: $showTextSizes) {
                        PhotoTextSizePanel(model: model)
                            .presentationCompactAdaptation(.popover)
                            .lavenderPanel()
                    }
                }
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
            Button { model.copySelection() } label: { Image(systemName: "doc.on.doc").frame(width: 38, height: 34) }
                .accessibilityLabel("Copier")
            Button { model.cutSelection() } label: { Image(systemName: "scissors").frame(width: 38, height: 34) }
                .accessibilityLabel("Couper")
            Button { model.duplicateSelection() } label: { Image(systemName: "plus.square.on.square").frame(width: 38, height: 34) }
            Button(role: .destructive) { model.deleteSelection() } label: { Image(systemName: "trash").frame(width: 38, height: 34) }
            Button { model.dismissSelection() } label: { Image(systemName: "checkmark").frame(width: 38, height: 34) }
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(.horizontal, 6)
        .background(Theme.floating, in: Capsule())
        .overlay(Capsule().stroke(Theme.floatingBorder, lineWidth: 1))
        .foregroundStyle(Theme.ink)
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .environment(\.colorScheme, .light)
    }

    // MARK: Taille du texte d'une photo

    /// Cadres (coordonnées de page) du texte de la diapo et des notes de l'IA.
    static func blocks(of p: SlidePhoto) -> [PhotoTextBlock] {
        var out: [PhotoTextBlock] = []
        var y = p.origin.y + p.imageHeight
        if p.showText, !p.displayedText.isEmpty {
            out.append(PhotoTextBlock(part: .text, rect: CGRect(x: p.origin.x, y: y + p.spacing, width: p.width,
                                                                height: max(p.textHeight - p.spacing, 8))))
        }
        y += p.textHeight + p.diagramHeight
        if p.showNotes, !p.notes.isEmpty, p.notesInBox != true {
            let top = y + SideNoteLayout.topGap * p.scale
            out.append(PhotoTextBlock(part: .notes, rect: CGRect(x: p.origin.x, y: top, width: p.width,
                                                                 height: max(p.notesHeight - SideNoteLayout.topGap * p.scale, 8))))
        }
        return out
    }

    @ViewBuilder
    private func textSizeHandles(_ photo: SlidePhoto, k: CGFloat) -> some View {
        ForEach(Self.blocks(of: photo)) { block in
            let r = block.rect
            let dragging = sizeDrag?.part == block.part
            let size = block.part == .text ? photo.fontSize : photo.notesFontSize
            // Cadre du bloc (visible pendant le geste).
            if dragging {
                Rectangle()
                    .stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .frame(width: r.width + 6, height: r.height + 6)
                    .position(x: r.midX, y: r.midY)
                    .allowsHitTesting(false)
                Text("\(block.part.label) : \(String(format: size < 10 ? "%.1f" : "%.0f", size)) pt")
                    .font(.system(size: 12, weight: .bold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Theme.ink, in: Capsule())
                    .scaleEffect(k)
                    .position(x: r.midX, y: max(r.minY - 16 * k, 10 * k))
                    .allowsHitTesting(false)
            }
            // Poignée à droite du bloc : glisser vers le bas = plus grand, vers le haut = plus petit.
            VStack(spacing: 0) {
                Image(systemName: "chevron.up").font(.system(size: 7, weight: .heavy))
                Image(systemName: block.part == .text ? "textformat.size" : "sparkles").font(.system(size: 11, weight: .bold))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .heavy))
            }
            .foregroundStyle(dragging ? .white : Theme.ink)
            .frame(width: 26, height: 44)
            .background(Capsule().fill(dragging ? Theme.ink : .white).overlay(Capsule().stroke(Theme.ink, lineWidth: 1.5)))
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            .frame(width: 44, height: 56)
            .contentShape(Rectangle())
            .scaleEffect(k)
            .position(x: r.maxX + 22 * k, y: r.midY)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("selpage"))
                .onChanged { v in
                    if sizeDrag?.part != block.part {
                        sizeDrag = (block.part, size)
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    guard let start = sizeDrag?.start else { return }
                    // 150 pt de glissé à l'écran = taille doublée (ou divisée par deux) ; pas d'un demi-point.
                    let target = start * pow(2, v.translation.height / (150 * k))
                    let range = SlidePhoto.manualSizeRange
                    let new = (min(max(target, range.lowerBound), range.upperBound) * 2).rounded() / 2
                    model.updateSelectedPhoto { p in
                        if block.part == .text { p.textSize = new } else { p.notesSize = new }
                    }
                }
                .onEnded { _ in sizeDrag = nil })
            .accessibilityLabel(block.part == .text ? "Taille du texte de la diapo" : "Taille des notes de l'IA")
        }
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

/// Bloc de texte d'une photo (texte de la diapo ou notes de l'IA) et son cadre sur la page.
struct PhotoTextBlock: Identifiable {
    let part: PhotoTextPart
    let rect: CGRect
    var id: PhotoTextPart { part }
}

/// Parties texte d'une photo, réglables indépendamment de la photo.
enum PhotoTextPart: String, Hashable {
    case text, notes
    var label: String { self == .text ? "Texte" : "Notes" }
}

/// Taille du texte de la diapo et des notes de l'IA : curseurs, ou « Automatique ».
struct PhotoTextSizePanel: View {
    let model: NotebookEditorModel

    var body: some View {
        if let photo = model.selection?.photos.first {
            VStack(alignment: .leading, spacing: 18) {
                Label("Taille du texte", systemImage: "textformat.size").font(.headline)
                if photo.showText, !photo.displayedText.isEmpty {
                    row("Texte de la diapo", icon: "text.below.photo", size: photo.fontSize, manual: photo.textSize != nil) { v in
                        model.updateSelectedPhoto { $0.textSize = v }
                    }
                }
                if photo.showNotes, !photo.notes.isEmpty, photo.notesInBox != true {
                    row("Notes de l'IA", icon: "sparkles", size: photo.notesFontSize, manual: photo.notesSize != nil) { v in
                        model.updateSelectedPhoto { $0.notesSize = v }
                    }
                }
                Text("Indépendant de la taille de la photo. Automatique : le texte suit la photo et se réduit s'il est long, pour tenir sur la page. Astuce : tu peux aussi tirer les poignées à droite du texte.")
                    .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6))
            }
            .foregroundStyle(Theme.ink)
            .padding(18)
            .frame(width: 320)
        }
    }

    private func row(_ title: String, icon: String, size: CGFloat, manual: Bool, set: @escaping (CGFloat?) -> Void) -> some View {
        let r = SlidePhoto.manualSizeRange
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: size < 10 ? "%.1f pt" : "%.0f pt", size))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
            }
            Slider(value: Binding(get: { Double(size) }, set: { set((CGFloat($0) * 2).rounded() / 2) }),
                   in: Double(r.lowerBound)...Double(r.upperBound))
            Toggle("Automatique", isOn: Binding(get: { !manual }, set: { auto in set(auto ? nil : size) }))
                .font(.caption)
        }
    }
}
